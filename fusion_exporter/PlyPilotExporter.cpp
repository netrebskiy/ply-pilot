#include "brp0_format.h"

#include <Core/Application/Application.h>
#include <Core/Application/Document.h>
#include <Core/Application/Product.h>
#include <Core/Geometry/Arc3D.h>
#include <Core/Geometry/BoundingBox3D.h>
#include <Core/Geometry/Circle3D.h>
#include <Core/Geometry/Curve3D.h>
#include <Core/Geometry/Cylinder.h>
#include <Core/Geometry/Ellipse3D.h>
#include <Core/Geometry/EllipticalArc3D.h>
#include <Core/Geometry/Line3D.h>
#include <Core/Geometry/Matrix3D.h>
#include <Core/Geometry/NurbsCurve3D.h>
#include <Core/Geometry/Plane.h>
#include <Core/Geometry/Point3D.h>
#include <Core/Geometry/Surface.h>
#include <Core/Geometry/SurfaceEvaluator.h>
#include <Core/Geometry/Vector3D.h>
#include <Core/UserInterface/Command.h>
#include <Core/UserInterface/CommandControl.h>
#include <Core/UserInterface/CommandCreatedEvent.h>
#include <Core/UserInterface/CommandCreatedEventArgs.h>
#include <Core/UserInterface/CommandCreatedEventHandler.h>
#include <Core/UserInterface/CommandDefinition.h>
#include <Core/UserInterface/CommandDefinitions.h>
#include <Core/UserInterface/CommandEvent.h>
#include <Core/UserInterface/CommandEventArgs.h>
#include <Core/UserInterface/CommandEventHandler.h>
#include <Core/UserInterface/FileDialog.h>
#include <Core/UserInterface/ToolbarControl.h>
#include <Core/UserInterface/ToolbarControls.h>
#include <Core/UserInterface/ToolbarPanel.h>
#include <Core/UserInterface/ToolbarPanelList.h>
#include <Core/UserInterface/UserInterface.h>
#include <Fusion/BRep/BRepBodies.h>
#include <Fusion/BRep/BRepBody.h>
#include <Fusion/BRep/BRepCoEdge.h>
#include <Fusion/BRep/BRepCoEdges.h>
#include <Fusion/BRep/BRepEdge.h>
#include <Fusion/BRep/BRepEdges.h>
#include <Fusion/BRep/BRepFace.h>
#include <Fusion/BRep/BRepFaces.h>
#include <Fusion/BRep/BRepLoop.h>
#include <Fusion/BRep/BRepLoops.h>
#include <Fusion/BRep/BRepVertex.h>
#include <Fusion/Components/Component.h>
#include <Fusion/Components/Occurrence.h>
#include <Fusion/Components/OccurrenceList.h>
#include <Fusion/Components/Occurrences.h>
#include <Fusion/Fusion/Design.h>
#include <Fusion/SheetMetal/FlatPattern.h>
#include <Fusion/MeshData/MeshManager.h>
#include <Fusion/MeshData/TriangleMesh.h>
#include <Fusion/MeshData/TriangleMeshList.h>

#include <chrono>
#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <deque>
#include <fstream>
#include <limits>
#include <memory>
#include <sstream>
#include <stdexcept>
#include <string>
#include <thread>
#include <unordered_map>
#include <vector>

using namespace adsk::core;
using namespace adsk::fusion;

namespace {

const std::string CMD_ID = "PlyPilotSendDesignCmd";
const std::string CMD_NAME = "Send to Ply-Pilot";
const std::string CMD_DESC = "Serialize B-Rep design data (BRP0 v2) and POST immediately to Ply-Pilot.";

const std::string EXPORT_FILE_CMD_ID = "PlyPilotExportFileCmd";
const std::string EXPORT_FILE_CMD_NAME = "Export BRP0 File (Ply-Pilot)";
const std::string EXPORT_FILE_CMD_DESC = "Serialize B-Rep design data (BRP0 v2) and save to a .brp0 file.";

const std::string PANEL_ID = "SolidScriptsAddinsPanel";

Ptr<Application> g_app;
Ptr<UserInterface> g_ui;

// Persistent in-memory + disk-backed component cache keyed by Component.entityToken
std::unordered_map<std::string, brp0::CachedComponentData> g_comp_cache;
bool g_disk_cache_loaded = false;
std::unique_ptr<brp0::ParallelPool> g_pool;
std::thread g_cache_save_thread;
int g_matrix_layout = -1; // -1 = untested, 1 = row-major, 2 = col-major, 0 = fallback

using xclock = std::chrono::steady_clock;

inline double ms_since(xclock::time_point t0) {
    return std::chrono::duration<double, std::milli>(xclock::now() - t0).count();
}

// Per-export breakdown of extract_brep_body_cached. Fusion API calls run on the main thread only,
// so a single global reset at the start of each export is enough.
struct ExtractProfile {
    double body_ms[3] = {0.0, 0.0, 0.0}; // indexed by MeshExtractPolicy: surface, flat, display
    size_t bodies[3] = {0, 0, 0};
    double face_geom_ms = 0.0;           // face->geometry(), surface type, plane/cylinder data
    double loops_ms = 0.0;               // loops + coedges, includes edge_ms
    double edge_ms = 0.0;                // serialize_edge_to_cache (edge curve geometry)
    double mesh_fetch_ms = 0.0;          // meshManager()->displayMeshes() + LOD pick
    double mesh_read_ms = 0.0;           // node/normal/index arrays + conversion
    double area_ms = 0.0;                // all area work, includes area_api_ms
    double area_api_ms = 0.0;            // face->area() fallback
    double bbox_ms = 0.0;
    double disk_load_ms = 0.0;
    size_t disk_entries = 0;
    size_t faces = 0;
    size_t planar_faces = 0;
    size_t coedges = 0;
    size_t edges = 0;
    size_t meshes = 0;                   // faces meshed from Fusion's display meshes
    size_t mesh_verts = 0;
    size_t area_api_calls = 0;
    size_t miss_absent = 0;              // component not in cache
    size_t miss_stale = 0;               // component cached but revision IDs changed
};
ExtractProfile g_xprof;

void ensure_runtime_initialized() {
    if (!g_pool) {
        g_pool = std::make_unique<brp0::ParallelPool>();
    }
    if (!g_disk_cache_loaded) {
        g_disk_cache_loaded = true;
        const std::string cpath = brp0::get_default_cache_path();
        if (!cpath.empty()) {
            const auto t_load0 = xclock::now();
            brp0::load_component_cache_file(cpath, g_comp_cache);
            g_xprof.disk_load_ms = ms_since(t_load0);
            g_xprof.disk_entries = g_comp_cache.size();
        }
    }
}

void join_cache_save_thread() {
    if (g_cache_save_thread.joinable()) {
        g_cache_save_thread.join();
    }
}

void schedule_async_cache_save() {
    const std::string cpath = brp0::get_default_cache_path();
    if (cpath.empty() || g_comp_cache.empty()) return;
    join_cache_save_thread();
    std::vector<uint8_t> blob = brp0::serialize_component_cache(g_comp_cache);
    if (blob.empty()) return;
    g_cache_save_thread = std::thread([cpath, blob = std::move(blob)]() {
        brp0::save_component_cache_file(cpath, blob);
    });
}

struct ExportTimings {
    double tree_ms = 0.0;
    double cache_chk_ms = 0.0;
    double cold_ext_ms = 0.0;
    double emit_ms = 0.0;
    double post_ms = 0.0;
    double total_ms = 0.0;
    size_t cache_hits = 0;
    size_t cache_misses = 0;
    size_t proxy_fallbacks = 0;
    size_t threads = 1;
};

enum class MeshExtractPolicy {
    None,
    FlatOnlyNurbs,
    DisplaySmartLOD,
};

inline void pt_to_mm(const Ptr<Point3D>& pt, double out_mm[3]) {
    double x = 0.0, y = 0.0, z = 0.0;
    if (pt) pt->getData(x, y, z);
    out_mm[0] = x * brp0::CM_TO_MM;
    out_mm[1] = y * brp0::CM_TO_MM;
    out_mm[2] = z * brp0::CM_TO_MM;
}

inline void vec_to_arr(const Ptr<Vector3D>& v, double out[3]) {
    if (v) {
        out[0] = v->x();
        out[1] = v->y();
        out[2] = v->z();
    } else {
        out[0] = out[1] = out[2] = 0.0;
    }
}

inline void normalize_arr3(double v[3]) {
    const double len = std::sqrt(v[0] * v[0] + v[1] * v[1] + v[2] * v[2]);
    if (len > 1e-12) {
        const double inv = 1.0 / len;
        v[0] *= inv;
        v[1] *= inv;
        v[2] *= inv;
    }
}

inline uint32_t classify_surface(const Ptr<Surface>& geom) {
    if (!geom) return brp0::SURFACE_OTHER;
    switch (geom->surfaceType()) {
    case PlaneSurfaceType:    return brp0::SURFACE_PLANE;
    case CylinderSurfaceType: return brp0::SURFACE_CYLINDER;
    case ConeSurfaceType:     return brp0::SURFACE_CONE;
    case SphereSurfaceType:   return brp0::SURFACE_SPHERE;
    case TorusSurfaceType:    return brp0::SURFACE_TORUS;
    case NurbsSurfaceType:    return brp0::SURFACE_NURBS;
    default:                  return brp0::SURFACE_OTHER;
    }
}

inline std::string sanitize_filename(const std::string& name) {
    const char* invalid = "<>:\"/\\|?*";
    std::string out;
    out.reserve(name.size());
    for (char ch : name) {
        if (std::strchr(invalid, ch)) {
            out.push_back('_');
        } else {
            out.push_back(ch);
        }
    }
    while (!out.empty() && (out.front() == ' ' || out.front() == '.')) out.erase(out.begin());
    while (!out.empty() && (out.back() == ' ' || out.back() == '.')) out.pop_back();
    return out.empty() ? "FusionDesign" : out;
}

inline std::string get_server_url() {
    char* env_url = nullptr;
    size_t len = 0;
    if (_dupenv_s(&env_url, &len, "PLY_PILOT_URL") == 0 && env_url != nullptr) {
        std::string res = (env_url[0] != '\0') ? std::string(env_url) : std::string(brp0::DEFAULT_SERVER_URL);
        std::free(env_url);
        return res;
    }
    return std::string(brp0::DEFAULT_SERVER_URL);
}

inline int detect_matrix_layout() {
    Ptr<Matrix3D> m = Matrix3D::create();
    if (!m) return 0;
    Ptr<Point3D> o = Point3D::create(10.0, 20.0, 30.0);
    Ptr<Vector3D> vx = Vector3D::create(0.0, 1.0, 0.0);
    Ptr<Vector3D> vy = Vector3D::create(-1.0, 0.0, 0.0);
    Ptr<Vector3D> vz = Vector3D::create(0.0, 0.0, 1.0);
    if (!o || !vx || !vy || !vz || !m->setWithCoordinateSystem(o, vx, vy, vz)) return 0;
    const std::vector<double> a = m->asArray();
    if (a.size() != 16) return 0;
    if (std::fabs(a[3] - 10.0) < 1e-9 && std::fabs(a[7] - 20.0) < 1e-9 && std::fabs(a[11] - 30.0) < 1e-9 &&
        std::fabs(a[4] - 1.0) < 1e-9 && std::fabs(a[1] + 1.0) < 1e-9) {
        return 1; // row-major (m[row*4 + col])
    }
    if (std::fabs(a[12] - 10.0) < 1e-9 && std::fabs(a[13] - 20.0) < 1e-9 && std::fabs(a[14] - 30.0) < 1e-9 &&
        std::fabs(a[1] - 1.0) < 1e-9 && std::fabs(a[4] + 1.0) < 1e-9) {
        return 2; // col-major (m[col*4 + row])
    }
    return 0;
}

inline brp0::RigidTransform read_occ_transform(const Ptr<Occurrence>& occ) {
    Ptr<Matrix3D> mat = occ->transform2();
    if (!mat) return brp0::RigidTransform::identity();
    if (g_matrix_layout < 0) {
        g_matrix_layout = detect_matrix_layout();
    }
    if (g_matrix_layout == 1 || g_matrix_layout == 2) {
        const std::vector<double> arr = mat->asArray();
        if (arr.size() == 16) {
            return brp0::RigidTransform::from_matrix4x4_cm(arr.data(), g_matrix_layout == 1);
        }
    }
    Ptr<Point3D> origin;
    Ptr<Vector3D> x_ax, y_ax, z_ax;
    mat->getAsCoordinateSystem(origin, x_ax, y_ax, z_ax);
    double orig_cm[3] = {0.0, 0.0, 0.0};
    if (origin) origin->getData(orig_cm[0], orig_cm[1], orig_cm[2]);
    double x[3], y[3], z[3];
    vec_to_arr(x_ax, x);
    vec_to_arr(y_ax, y);
    vec_to_arr(z_ax, z);
    return brp0::RigidTransform::from_cm_axes(orig_cm, x, y, z);
}

uint32_t serialize_edge_to_cache(brp0::CachedBodyData& cache, const Ptr<BRepEdge>& edge) {
    brp0::BRP0_Edge e{};
    Ptr<Curve3D> geom = edge->geometry();
    if (geom) {
        auto emit_nurbs = [&](const Ptr<NurbsCurve3D>& nurbs) -> bool {
            std::vector<Ptr<Point3D>> ctrl_pts;
            int degree = 0;
            std::vector<double> knots;
            bool is_rational = false;
            std::vector<double> weights;
            bool is_periodic = false;
            if (nurbs && nurbs->getData(ctrl_pts, degree, knots, is_rational, weights, is_periodic) && !ctrl_pts.empty()) {
                const uint32_t ctrl_start = static_cast<uint32_t>(cache.nurbs_ctrls.size());
                for (size_t i = 0; i < ctrl_pts.size(); ++i) {
                    brp0::BRP0_Nurbs_Ctrl nc{};
                    pt_to_mm(ctrl_pts[i], nc.pos);
                    nc.weight = (is_rational && i < weights.size()) ? weights[i] : 1.0;
                    cache.nurbs_ctrls.push_back(nc);
                }
                const uint32_t knot_start = static_cast<uint32_t>(cache.nurbs_knots.size());
                if (!knots.empty()) {
                    cache.nurbs_knots.insert(cache.nurbs_knots.end(), knots.begin(), knots.end());
                }
                e.curve_type = brp0::CURVE_NURBS;
                e.nurbs_degree = static_cast<uint32_t>(degree);
                e.nurbs_ctrl_start = ctrl_start;
                e.nurbs_ctrl_count = static_cast<uint32_t>(ctrl_pts.size());
                e.nurbs_knot_start = knot_start;
                e.nurbs_knot_count = static_cast<uint32_t>(knots.size());
                cache.edges.push_back(e);
                return true;
            }
            return false;
        };

        switch (geom->curveType()) {
        case Line3DCurveType: {
            Ptr<Line3D> line = geom;
            Ptr<Point3D> sp, ep;
            if (line && line->getData(sp, ep)) {
                e.curve_type = brp0::CURVE_LINE;
                pt_to_mm(sp, e.p0);
                pt_to_mm(ep, e.p1);
                cache.edges.push_back(e);
                return static_cast<uint32_t>(cache.edges.size() - 1);
            }
            break;
        }
        case Arc3DCurveType: {
            Ptr<Arc3D> arc = geom;
            Ptr<Point3D> center;
            Ptr<Vector3D> normal, ref_vec;
            double radius = 0.0, start_ang = 0.0, end_ang = 0.0;
            if (arc && arc->getData(center, normal, ref_vec, radius, start_ang, end_ang)) {
                e.curve_type = brp0::CURVE_ARC;
                pt_to_mm(center, e.p0);
                vec_to_arr(normal, e.p1);
                vec_to_arr(ref_vec, e.p2);
                e.radius = radius * brp0::CM_TO_MM;
                e.start_angle = start_ang;
                e.end_angle = end_ang;
                cache.edges.push_back(e);
                return static_cast<uint32_t>(cache.edges.size() - 1);
            }
            break;
        }
        case Circle3DCurveType: {
            Ptr<Circle3D> circ = geom;
            Ptr<Point3D> center;
            Ptr<Vector3D> normal;
            double radius = 0.0;
            if (circ && circ->getData(center, normal, radius)) {
                e.curve_type = brp0::CURVE_CIRCLE;
                pt_to_mm(center, e.p0);
                vec_to_arr(normal, e.p1);
                e.radius = radius * brp0::CM_TO_MM;
                cache.edges.push_back(e);
                return static_cast<uint32_t>(cache.edges.size() - 1);
            }
            break;
        }
        case Ellipse3DCurveType: {
            Ptr<Ellipse3D> ell = geom;
            Ptr<Point3D> center;
            Ptr<Vector3D> normal, major_ax;
            double maj_r = 0.0, min_r = 0.0;
            if (ell && ell->getData(center, normal, major_ax, maj_r, min_r)) {
                e.curve_type = brp0::CURVE_ELLIPSE;
                pt_to_mm(center, e.p0);
                vec_to_arr(normal, e.p1);
                vec_to_arr(major_ax, e.p2);
                e.radius = maj_r * brp0::CM_TO_MM;
                e.minor_radius = min_r * brp0::CM_TO_MM;
                cache.edges.push_back(e);
                return static_cast<uint32_t>(cache.edges.size() - 1);
            }
            break;
        }
        case EllipticalArc3DCurveType: {
            Ptr<EllipticalArc3D> earc = geom;
            if (earc) {
                Ptr<NurbsCurve3D> nurbs = earc->asNurbsCurve();
                if (emit_nurbs(nurbs)) {
                    return static_cast<uint32_t>(cache.edges.size() - 1);
                }
            }
            break;
        }
        case NurbsCurve3DCurveType: {
            Ptr<NurbsCurve3D> nurbs = geom;
            if (emit_nurbs(nurbs)) {
                return static_cast<uint32_t>(cache.edges.size() - 1);
            }
            break;
        }
        default:
            break;
        }
    }

    // Fallback: straight chord between startVertex and endVertex
    e.curve_type = brp0::CURVE_LINE;
    Ptr<BRepVertex> sv = edge->startVertex();
    Ptr<BRepVertex> ev = edge->endVertex();
    if (sv) pt_to_mm(sv->geometry(), e.p0);
    if (ev) pt_to_mm(ev->geometry(), e.p1);
    cache.edges.push_back(e);
    return static_cast<uint32_t>(cache.edges.size() - 1);
}

Ptr<TriangleMesh> select_face_mesh(const Ptr<BRepFace>& face, uint32_t surf_type, MeshExtractPolicy policy) {
    if (policy == MeshExtractPolicy::None) return nullptr;
    if (policy == MeshExtractPolicy::FlatOnlyNurbs &&
        surf_type != brp0::SURFACE_NURBS &&
        surf_type != brp0::SURFACE_OTHER) {
        return nullptr;
    }

    Ptr<MeshManager> mm = face->meshManager();
    if (!mm) return nullptr;
    Ptr<TriangleMeshList> dmeshes = mm->displayMeshes();
    if (!dmeshes) return nullptr;

    if (surf_type == brp0::SURFACE_PLANE) {
        // Planar faces have zero curvature: pick coarsest cached LOD (largest surfaceTolerance)
        const size_t cnt = dmeshes->count();
        if (cnt == 0) return nullptr;
        Ptr<TriangleMesh> coarsest = dmeshes->item(0);
        if (cnt == 1) return coarsest;
        double best_tol = coarsest ? coarsest->surfaceTolerance() : -1.0;
        for (size_t i = 1; i < cnt; ++i) {
            Ptr<TriangleMesh> cand = dmeshes->item(i);
            if (cand) {
                const double tol = cand->surfaceTolerance();
                if (tol > best_tol) {
                    best_tol = tol;
                    coarsest = cand;
                }
            }
        }
        return coarsest;
    }

    return dmeshes->bestMesh();
}

brp0::CachedBodyData extract_brep_body_cached(
    const Ptr<BRepBody>& body,
    MeshExtractPolicy mesh_policy,
    bool use_evaluator_for_planar
) {
    const auto t_body0 = xclock::now();
    brp0::CachedBodyData data;
    data.body_name = body->name();
    data.revision_id = body->revisionId();

    Ptr<BRepFaces> faces = body->faces();
    const size_t face_count = faces ? faces->count() : 0;
    data.faces.reserve(face_count);
    data.loops.reserve(face_count * 2);
    data.coedges.reserve(face_count * 6);
    data.edges.reserve(face_count * 3);
    if (mesh_policy != MeshExtractPolicy::None) {
        data.mesh_verts.reserve(face_count * 8);
        data.mesh_indices.reserve(face_count * 18);
    }

    std::unordered_map<int, uint32_t> edge_id_map;
    edge_id_map.reserve(face_count * 4 + 8);

    for (size_t fi = 0; fi < face_count; ++fi) {
        Ptr<BRepFace> face = faces->item(fi);
        if (!face) continue;
        ++g_xprof.faces;
        const auto t_geom0 = xclock::now();

        const uint32_t local_face_id = static_cast<uint32_t>(data.faces.size());
        Ptr<Surface> geom = face->geometry();
        const uint32_t surf_type = classify_surface(geom);

        brp0::BRP0_Face f{};
        f.normal[2] = 1.0;
        f.u_axis[0] = 1.0;
        f.v_axis[1] = 1.0;
        f.surface_type = surf_type;
        f.area = 0.0;

        if (surf_type == brp0::SURFACE_PLANE) {
            Ptr<Plane> plane = geom;
            if (plane) {
                pt_to_mm(plane->origin(), f.origin);
                vec_to_arr(plane->uDirection(), f.u_axis);
                if (use_evaluator_for_planar) {
                    Ptr<SurfaceEvaluator> eval = face->evaluator();
                    Ptr<Vector3D> eval_n;
                    if (eval && eval->getNormalAtPoint(face->pointOnFace(), eval_n) && eval_n) {
                        vec_to_arr(eval_n, f.normal);
                    } else {
                        vec_to_arr(plane->normal(), f.normal);
                        if (face->isParamReversed()) {
                            f.normal[0] = -f.normal[0];
                            f.normal[1] = -f.normal[1];
                            f.normal[2] = -f.normal[2];
                        }
                    }
                } else {
                    // Direct Plane.normal + BRepFace.isParamReversed avoids pointOnFace solver
                    vec_to_arr(plane->normal(), f.normal);
                    if (face->isParamReversed()) {
                        f.normal[0] = -f.normal[0];
                        f.normal[1] = -f.normal[1];
                        f.normal[2] = -f.normal[2];
                    }
                }
                normalize_arr3(f.normal);
                // Construct strict right-handed v_axis = cross(n, u) locally (avoids plane->vDirection() API call)
                f.v_axis[0] = f.normal[1] * f.u_axis[2] - f.normal[2] * f.u_axis[1];
                f.v_axis[1] = f.normal[2] * f.u_axis[0] - f.normal[0] * f.u_axis[2];
                f.v_axis[2] = f.normal[0] * f.u_axis[1] - f.normal[1] * f.u_axis[0];
                normalize_arr3(f.v_axis);
            }
        } else if (surf_type == brp0::SURFACE_CYLINDER) {
            Ptr<Cylinder> cyl = geom;
            Ptr<Point3D> origin;
            Ptr<Vector3D> axis;
            double radius = 0.0;
            if (cyl && cyl->getData(origin, axis, radius)) {
                pt_to_mm(origin, f.origin);
                vec_to_arr(axis, f.normal);
                normalize_arr3(f.normal);
                if (radius > 0 && std::isfinite(radius)) {
                    data.radii.push_back({radius * brp0::CM_TO_MM, local_face_id, 0});
                }
            }
        }

        g_xprof.face_geom_ms += ms_since(t_geom0);
        if (surf_type == brp0::SURFACE_PLANE) ++g_xprof.planar_faces;
        const auto t_loops0 = xclock::now();

        const uint32_t loop_start = static_cast<uint32_t>(data.loops.size());
        Ptr<BRepLoops> loops = face->loops();
        const size_t loop_cnt = loops ? loops->count() : 0;
        for (size_t li = 0; li < loop_cnt; ++li) {
            Ptr<BRepLoop> loop = loops->item(li);
            if (!loop) continue;

            const uint32_t local_loop_id = static_cast<uint32_t>(data.loops.size());
            const uint32_t ce_start = static_cast<uint32_t>(data.coedges.size());

            Ptr<BRepCoEdges> coedges = loop->coEdges();
            const size_t ce_cnt = coedges ? coedges->count() : 0;
            for (size_t ci = 0; ci < ce_cnt; ++ci) {
                Ptr<BRepCoEdge> coedge = coedges->item(ci);
                if (!coedge) continue;
                Ptr<BRepEdge> edge = coedge->edge();
                if (!edge) continue;

                const int tid = edge->tempId();
                uint32_t eid = 0;
                auto it = edge_id_map.find(tid);
                if (it != edge_id_map.end()) {
                    eid = it->second;
                } else {
                    const auto t_edge0 = xclock::now();
                    eid = serialize_edge_to_cache(data, edge);
                    g_xprof.edge_ms += ms_since(t_edge0);
                    ++g_xprof.edges;
                    edge_id_map.emplace(tid, eid);
                }

                brp0::BRP0_CoEdge ce{};
                ce.edge_id = eid;
                ce.loop_id = local_loop_id;
                ce.is_opposed_to_edge = coedge->isOpposedToEdge() ? 1u : 0u;
                data.coedges.push_back(ce);
                ++g_xprof.coedges;
            }

            brp0::BRP0_Loop lp{};
            lp.face_id = local_face_id;
            lp.coedge_start = ce_start;
            lp.coedge_count = static_cast<uint32_t>(data.coedges.size()) - ce_start;
            lp.is_outer = loop->isOuter() ? 1u : 0u;
            data.loops.push_back(lp);
        }

        g_xprof.loops_ms += ms_since(t_loops0);

        const uint32_t mesh_idx_start = static_cast<uint32_t>(data.mesh_indices.size());
        const auto t_mesh0 = xclock::now();
        Ptr<TriangleMesh> mesh = select_face_mesh(face, surf_type, mesh_policy);
        g_xprof.mesh_fetch_ms += ms_since(t_mesh0);
        if (mesh) {
            const auto t_read0 = xclock::now();
            const std::vector<float> coords = mesh->nodeCoordinatesAsFloat();
            const std::vector<float> normals = mesh->normalVectorsAsFloat();
            const std::vector<int> indices = mesh->nodeIndices();

            const uint32_t base_vert = static_cast<uint32_t>(data.mesh_verts.size());
            const size_t vert_count = coords.size() / 3;
            const size_t norm_count = normals.size() / 3;
            for (size_t vi = 0; vi < vert_count; ++vi) {
                brp0::BRP0_Mesh_Vertex mv{};
                mv.pos[0] = coords[vi * 3 + 0] * static_cast<float>(brp0::CM_TO_MM);
                mv.pos[1] = coords[vi * 3 + 1] * static_cast<float>(brp0::CM_TO_MM);
                mv.pos[2] = coords[vi * 3 + 2] * static_cast<float>(brp0::CM_TO_MM);
                if (vi < norm_count) {
                    mv.normal[0] = normals[vi * 3 + 0];
                    mv.normal[1] = normals[vi * 3 + 1];
                    mv.normal[2] = normals[vi * 3 + 2];
                } else {
                    mv.normal[0] = static_cast<float>(f.normal[0]);
                    mv.normal[1] = static_cast<float>(f.normal[1]);
                    mv.normal[2] = static_cast<float>(f.normal[2]);
                }
                mv.face_id = local_face_id;
                mv.body_id = 0;
                data.mesh_verts.push_back(mv);
            }

            for (int idx : indices) {
                data.mesh_indices.push_back(base_vert + static_cast<uint32_t>(idx));
            }
            g_xprof.mesh_read_ms += ms_since(t_read0);
            ++g_xprof.meshes;
            g_xprof.mesh_verts += vert_count;
        }

        f.loop_start = loop_start;
        f.loop_count = static_cast<uint32_t>(data.loops.size()) - loop_start;
        f.mesh_index_start = mesh_idx_start;
        f.mesh_index_count = static_cast<uint32_t>(data.mesh_indices.size()) - mesh_idx_start;

        // Compute face area locally to avoid Fusion ASM face->area() integration overhead
        const auto t_area0 = xclock::now();
        if (surf_type == brp0::SURFACE_PLANE) {
            f.area = brp0::compute_planar_face_area_mm2(data, f, f.loop_start, f.loop_count);
            if (f.area <= 1e-12 && f.mesh_index_count > 0) {
                f.area = brp0::compute_mesh_area_mm2(
                    data.mesh_verts.data(), data.mesh_verts.size(),
                    data.mesh_indices.data() + f.mesh_index_start, f.mesh_index_count
                );
            }
        } else if (f.mesh_index_count > 0) {
            f.area = brp0::compute_mesh_area_mm2(
                data.mesh_verts.data(), data.mesh_verts.size(),
                data.mesh_indices.data() + f.mesh_index_start, f.mesh_index_count
            );
        } else {
            const auto t_api0 = xclock::now();
            f.area = face->area() * brp0::CM2_TO_MM2;
            g_xprof.area_api_ms += ms_since(t_api0);
            ++g_xprof.area_api_calls;
        }
        g_xprof.area_ms += ms_since(t_area0);
        data.faces.push_back(f);
    }

    const auto t_bb0 = xclock::now();
    Ptr<BoundingBox3D> bb = body->boundingBox();
    if (bb) {
        pt_to_mm(bb->minPoint(), data.bbox_min);
        pt_to_mm(bb->maxPoint(), data.bbox_max);
    }
    g_xprof.bbox_ms += ms_since(t_bb0);
    data.valid = true;

    const size_t pi = static_cast<size_t>(mesh_policy);
    g_xprof.body_ms[pi] += ms_since(t_body0);
    ++g_xprof.bodies[pi];
    return data;
}

struct CollectedComponent {
    std::string token;
    std::string name;
    Ptr<Component> comp_obj;
    bool is_leaf = false;
    bool is_sheet_metal = false;
    uint32_t visible_qty = 0;
    Ptr<BRepBody> nat_disp;
    Ptr<BRepBody> nat_flat;
    std::vector<Ptr<BRepBody>> nat_surfaces;
    Ptr<Occurrence> first_occ;
    brp0::RigidTransform first_xf;
    bool has_first_xf = false;
    uint32_t flat_body_id = brp0::U32_MAX_VAL;
    uint32_t score_body_start = 0;
    uint32_t score_body_count = 0;
};

// Read the native pattern afresh, even on body-cache hits. A companion
// solid and the independent FlatPattern product can change separately.
void collect_bends(const CollectedComponent& comp, uint32_t ci,
                   const brp0::CachedBodyData& display, std::vector<brp0::BendRecord>& out) {
    const auto& xf = comp.first_xf;
    for (const auto& radius : display.radii) {
        if (radius.face >= display.faces.size()) continue;
        const auto& face = display.faces[radius.face];
        if (face.surface_type != brp0::SURFACE_CYLINDER) continue;
        brp0::BendRecord r{};
        r.component_idx = ci;
        r.kind = brp0::CYLINDER;
        xf.transform_point(face.origin, r.a);
        xf.transform_vec(face.normal, r.b);
        r.value = radius.mm;
        out.push_back(r);
    }

    Ptr<FlatPattern> fp = comp.comp_obj->flatPattern();
    if (!fp || fp->foldedBody() != comp.nat_disp || !fp->flatBody()) return;
    Ptr<BRepFace> top = fp->topFace();
    if (!top) return;
    Ptr<Plane> plane = top->geometry();
    if (!plane) return;
    brp0::BendRecord frame{};
    frame.component_idx = ci;
    frame.kind = brp0::TOP_FRAME;
    double p[3], n[3], u[3];
    pt_to_mm(plane->origin(), p);
    vec_to_arr(plane->normal(), n);
    vec_to_arr(plane->uDirection(), u);
    if (top->isParamReversed()) for (double& v : n) v = -v;
    xf.transform_point(p, frame.a);
    xf.transform_vec(n, frame.b);
    xf.transform_vec(u, frame.u);
    out.push_back(frame);

    auto wire = [&](const Ptr<BRepEdge>& edge, brp0::BendKind kind) -> bool {
        if (!edge) return false;
        Ptr<Line3D> line = edge->geometry();
        Ptr<Point3D> start, end;
        if (!line || !line->getData(start, end) || !start || !end) return false;
        brp0::BendRecord r{};
        r.component_idx = ci;
        r.kind = kind;
        if (kind == brp0::BEND_UP) {
            bool up = false;
            if (!fp->getBendInfo(edge, up, r.value) || !std::isfinite(r.value)) return false;
            r.kind = up ? brp0::BEND_UP : brp0::BEND_DOWN;
        }
        pt_to_mm(start, p);
        xf.transform_point(p, r.a);
        pt_to_mm(end, p);
        xf.transform_point(p, r.b);
        out.push_back(r);
        return true;
    };
    // A complete rectangular outline lets the reader verify registration.
    // Leave other outlines unregistered, retaining their native bend wires.
    Ptr<BRepLoops> loops = top->loops();
    const size_t loop_count = loops ? loops->count() : 0;
    for (size_t i = 0; i < loop_count; ++i) {
        Ptr<BRepLoop> loop = loops->item(i);
        if (!loop || !loop->isOuter()) continue;
        Ptr<BRepCoEdges> sides = loop->coEdges();
        if (!sides || sides->count() != 4) break;
        const size_t first = out.size();
        for (size_t j = 0; j < 4; ++j) {
            Ptr<BRepCoEdge> co = sides->item(j);
            if (!co || !wire(co->edge(), brp0::OUTLINE)) { out.resize(first); break; }
        }
        break;
    }
    for (bool extent : {false, true}) {
        Ptr<BRepBody> body = extent ? fp->extentLinesBody() : fp->bendLinesBody();
        if (!body) continue;
        Ptr<BRepEdges> edges = body->edges();
        const size_t count = edges ? edges->count() : 0;
        const size_t first = out.size();
        for (size_t i = 0; i < count; ++i) {
            if (!wire(edges->item(i), extent ? brp0::EXTENT : brp0::BEND_UP)) {
                out.resize(first);
                break;
            }
        }
    }
}

struct CollectedNode {
    uint32_t parent_idx = brp0::U32_MAX_VAL;
    uint32_t comp_idx = brp0::U32_MAX_VAL;
    std::string occ_name;
    uint32_t depth = 0;
    bool is_leaf = false;
    Ptr<Occurrence> occ_obj;
    brp0::RigidTransform xf;
    uint32_t display_body_id = brp0::U32_MAX_VAL;
};

inline bool is_occ_visible(const Ptr<Occurrence>& occ) {
    return occ && occ->isLightBulbOn() && occ->isVisible();
}

// Lazy fallback only for non-rigid (e.g. non-uniformly scaled) occurrences
void find_occ_proxy_bodies(
    const Ptr<Occurrence>& occ,
    Ptr<BRepBody>& out_disp,
    Ptr<BRepBody>& out_flat,
    std::vector<Ptr<BRepBody>>& out_surfaces
) {
    out_disp = nullptr;
    out_flat = nullptr;
    out_surfaces.clear();
    if (!occ) return;
    Ptr<BRepBodies> all_bodies = occ->bRepBodies();
    const size_t body_cnt = all_bodies ? all_bodies->count() : 0;
    Ptr<BRepBody> sheet_solid;
    Ptr<BRepBody> reg_solid;
    for (size_t bi = 0; bi < body_cnt; ++bi) {
        Ptr<BRepBody> b = all_bodies->item(bi);
        if (!b) continue;
        if (b->isSolid()) {
            if (b->isSheetMetal()) {
                if (!sheet_solid) sheet_solid = b;
            } else {
                if (!reg_solid) reg_solid = b;
            }
        } else if (b->isVisible()) {
            out_surfaces.push_back(b);
        }
    }
    out_disp = sheet_solid ? sheet_solid : reg_solid;
    out_flat = reg_solid;
}

void validate_and_collect_tree(
    const Ptr<Component>& root_comp,
    std::vector<CollectedComponent>& out_comps,
    std::vector<CollectedNode>& out_nodes,
    std::vector<std::string>& out_errors
) {
    out_comps.clear();
    out_nodes.clear();
    out_errors.clear();

    Ptr<BRepBodies> root_bodies = root_comp ? root_comp->bRepBodies() : nullptr;
    const size_t root_body_cnt = root_bodies ? root_bodies->count() : 0;
    if (root_body_cnt > 0) {
        out_errors.push_back(
            "Root component contains " + std::to_string(root_body_cnt) +
            " body/bodies. Move all bodies into components."
        );
    }

    struct InspectedComponent {
        std::string token;
        std::string name;
        Ptr<Component> comp_obj;
        bool has_children = false;
        bool is_sheet_metal = false;
        bool is_empty_leaf = false;
        bool has_error = false;
        size_t body_cnt = 0;
        size_t sheet_solid_cnt = 0;
        size_t reg_solid_cnt = 0;
        Ptr<BRepBody> nat_disp;
        Ptr<BRepBody> nat_flat;
        std::vector<Ptr<BRepBody>> nat_surfaces;
        uint32_t out_comp_idx = brp0::U32_MAX_VAL;
    };

    std::unordered_map<std::string, InspectedComponent> inspected;
    inspected.reserve(256);
    out_comps.reserve(256);
    out_nodes.reserve(1024);

    auto inspect_component = [&](const Ptr<Component>& comp_obj) -> InspectedComponent& {
        std::string tok = comp_obj->entityToken();
        if (tok.empty()) tok = comp_obj->name();
        auto it = inspected.find(tok);
        if (it != inspected.end()) {
            return it->second;
        }

        InspectedComponent ic;
        ic.token = tok;
        ic.name = comp_obj->name();
        if (ic.name.empty()) ic.name = "Component";
        ic.comp_obj = comp_obj;

        Ptr<Occurrences> comp_occs = comp_obj->occurrences();
        ic.has_children = (comp_occs && comp_occs->count() > 0);

        Ptr<BRepBodies> native_bodies = comp_obj->bRepBodies();
        ic.body_cnt = native_bodies ? native_bodies->count() : 0;

        if (!ic.has_children) {
            const bool bodies_folder_on = comp_obj->isBodiesFolderLightBulbOn();
            Ptr<BRepBody> sheet_solid;
            Ptr<BRepBody> reg_solid;
            for (size_t bi = 0; bi < ic.body_cnt; ++bi) {
                Ptr<BRepBody> b = native_bodies->item(bi);
                if (!b) continue;
                if (b->isSolid()) {
                    if (b->isSheetMetal()) {
                        if (ic.sheet_solid_cnt == 0) sheet_solid = b;
                        ++ic.sheet_solid_cnt;
                    } else {
                        if (ic.reg_solid_cnt == 0) reg_solid = b;
                        ++ic.reg_solid_cnt;
                    }
                } else if (bodies_folder_on && b->isLightBulbOn()) {
                    ic.nat_surfaces.push_back(b);
                }
            }
            if (ic.sheet_solid_cnt > 1 || ic.reg_solid_cnt > 1 ||
                (ic.sheet_solid_cnt == 1 && ic.reg_solid_cnt == 0)) {
                ic.has_error = true;
            } else if (ic.sheet_solid_cnt == 0 && ic.reg_solid_cnt == 0) {
                ic.is_empty_leaf = true;
            } else {
                ic.is_sheet_metal = (ic.sheet_solid_cnt == 1);
                ic.nat_disp = ic.is_sheet_metal ? sheet_solid : reg_solid;
                ic.nat_flat = reg_solid;
            }
        } else if (ic.body_cnt > 0) {
            ic.has_error = true;
        }

        auto res = inspected.emplace(std::move(tok), std::move(ic));
        return res.first->second;
    };

    auto ensure_out_comp = [&](
        InspectedComponent& ic,
        bool is_leaf,
        const Ptr<Occurrence>& first_occ,
        const brp0::RigidTransform& first_xf
    ) -> uint32_t {
        if (ic.out_comp_idx != brp0::U32_MAX_VAL) {
            out_comps[ic.out_comp_idx].visible_qty += 1;
            return ic.out_comp_idx;
        }
        const uint32_t ci = static_cast<uint32_t>(out_comps.size());
        ic.out_comp_idx = ci;
        CollectedComponent cc;
        cc.token = ic.token;
        cc.name = ic.name;
        cc.comp_obj = ic.comp_obj;
        cc.is_leaf = is_leaf;
        cc.is_sheet_metal = ic.is_sheet_metal;
        cc.visible_qty = 1;
        cc.nat_disp = ic.nat_disp;
        cc.nat_flat = ic.nat_flat;
        cc.nat_surfaces = ic.nat_surfaces;
        cc.first_occ = first_occ;
        cc.first_xf = first_xf;
        cc.has_first_xf = true;
        out_comps.push_back(std::move(cc));
        return ci;
    };

    auto visit_occ = [&](
        auto& self,
        const Ptr<Occurrence>& occ,
        uint32_t parent_node_idx,
        uint32_t depth,
        const std::string& path_prefix
    ) -> bool {
        if (!is_occ_visible(occ)) return false;
        Ptr<Component> comp_obj = occ->component();
        if (!comp_obj) return false;

        InspectedComponent& ic = inspect_component(comp_obj);
        if (ic.is_empty_leaf) return false;

        std::string occ_name = occ->name();
        if (occ_name.empty()) occ_name = ic.name;
        if (occ_name.empty()) occ_name = "Occurrence";

        if (ic.has_children) {
            const std::string full_path = path_prefix.empty() ? occ_name : (path_prefix + "/" + occ_name);
            if (ic.has_error) {
                out_errors.push_back(
                    "Hybrid component '" + full_path + "' contains both " +
                    std::to_string(ic.body_cnt) + " body/bodies and child components."
                );
                return false;
            }

            Ptr<OccurrenceList> child_occs = occ->childOccurrences();
            const size_t child_cnt = child_occs ? child_occs->count() : 0;
            if (child_cnt == 0) return false;

            const uint32_t asm_ci = ensure_out_comp(ic, false, occ, brp0::RigidTransform::identity());
            const uint32_t asm_node_idx = static_cast<uint32_t>(out_nodes.size());
            CollectedNode asm_node;
            asm_node.parent_idx = parent_node_idx;
            asm_node.comp_idx = asm_ci;
            asm_node.occ_name = occ_name;
            asm_node.depth = depth;
            asm_node.is_leaf = false;
            asm_node.occ_obj = occ;
            out_nodes.push_back(std::move(asm_node));

            bool kept_any = false;
            for (size_t i = 0; i < child_cnt; ++i) {
                Ptr<Occurrence> ch = child_occs->item(i);
                if (self(self, ch, asm_node_idx, depth + 1, full_path)) {
                    kept_any = true;
                }
            }
            if (!kept_any) {
                out_nodes.resize(asm_node_idx);
                out_comps[asm_ci].visible_qty -= 1;
                if (out_comps[asm_ci].visible_qty == 0 && asm_ci + 1 == out_comps.size()) {
                    ic.out_comp_idx = brp0::U32_MAX_VAL;
                    out_comps.pop_back();
                }
                return false;
            }
            return true;
        }

        if (ic.has_error) {
            const std::string full_path = path_prefix.empty() ? occ_name : (path_prefix + "/" + occ_name);
            if (ic.sheet_solid_cnt > 1) {
                out_errors.push_back(
                    "Leaf component '" + full_path + "' has " +
                    std::to_string(ic.sheet_solid_cnt) + " sheet-metal solid bodies (max 1)."
                );
            } else if (ic.reg_solid_cnt > 1) {
                out_errors.push_back(
                    "Leaf component '" + full_path + "' has " +
                    std::to_string(ic.reg_solid_cnt) + " regular solid bodies (max 1)."
                );
            } else if (ic.sheet_solid_cnt == 1 && ic.reg_solid_cnt == 0) {
                out_errors.push_back(
                    "Sheet-metal component '" + full_path + "' has no companion flat solid body."
                );
            }
            return false;
        }

        const brp0::RigidTransform xf = read_occ_transform(occ);
        const uint32_t ci = ensure_out_comp(ic, true, occ, xf);
        CollectedNode leaf_node;
        leaf_node.parent_idx = parent_node_idx;
        leaf_node.comp_idx = ci;
        leaf_node.occ_name = std::move(occ_name);
        leaf_node.depth = depth;
        leaf_node.is_leaf = true;
        leaf_node.occ_obj = occ;
        leaf_node.xf = xf;
        out_nodes.push_back(std::move(leaf_node));
        return true;
    };

    Ptr<Occurrences> top_occs = root_comp ? root_comp->occurrences() : nullptr;
    const size_t top_cnt = top_occs ? top_occs->count() : 0;
    for (size_t i = 0; i < top_cnt; ++i) {
        Ptr<Occurrence> top_occ = top_occs->item(i);
        visit_occ(visit_occ, top_occ, brp0::U32_MAX_VAL, 0, "");
    }
}

const brp0::CachedComponentData* ensure_component_cached(
    const CollectedComponent& cc,
    ExportTimings& timings
) {
    using clock = std::chrono::steady_clock;
    const auto tc0 = clock::now();

    if (!cc.nat_disp) return nullptr;
    const std::string comp_rev = cc.comp_obj->revisionId();
    const bool is_sm = cc.is_sheet_metal;
    const std::string disp_rev = cc.nat_disp->revisionId();
    const std::string flat_rev = (is_sm && cc.nat_flat) ? cc.nat_flat->revisionId() : std::string{};

    auto it = g_comp_cache.find(cc.token);
    if (it == g_comp_cache.end()) {
        ++g_xprof.miss_absent;
    } else {
        const brp0::CachedComponentData& e = it->second;
        bool match = (e.comp_revision_id == comp_rev) &&
                     (e.is_sheet_metal == is_sm) &&
                     (e.display_rev_id == disp_rev) &&
                     (e.flat_rev_id == flat_rev) &&
                     (e.score_rev_ids.size() == cc.nat_surfaces.size());
        if (match) {
            for (size_t si = 0; si < cc.nat_surfaces.size(); ++si) {
                if (e.score_rev_ids[si] != cc.nat_surfaces[si]->revisionId()) {
                    match = false;
                    break;
                }
            }
        }
        if (match) {
            timings.cache_chk_ms += std::chrono::duration<double, std::milli>(clock::now() - tc0).count();
            ++timings.cache_hits;
            return &it->second;
        }
        ++g_xprof.miss_stale;
    }

    const auto te0 = clock::now();
    timings.cache_chk_ms += std::chrono::duration<double, std::milli>(te0 - tc0).count();
    ++timings.cache_misses;

    brp0::CachedComponentData entry;
    entry.comp_revision_id = comp_rev;
    entry.is_sheet_metal = is_sm;
    entry.display_rev_id = disp_rev;
    entry.flat_rev_id = flat_rev;
    entry.display_body = extract_brep_body_cached(cc.nat_disp, MeshExtractPolicy::DisplaySmartLOD, false);
    if (is_sm && cc.nat_flat) {
        entry.flat_body = extract_brep_body_cached(cc.nat_flat, MeshExtractPolicy::FlatOnlyNurbs, false);
    }
    entry.score_rev_ids.reserve(cc.nat_surfaces.size());
    entry.score_bodies.reserve(cc.nat_surfaces.size());
    for (const Ptr<BRepBody>& sb : cc.nat_surfaces) {
        entry.score_rev_ids.push_back(sb->revisionId());
        entry.score_bodies.push_back(extract_brep_body_cached(sb, MeshExtractPolicy::None, false));
    }

    timings.cold_ext_ms += std::chrono::duration<double, std::milli>(clock::now() - te0).count();

    auto inserted = g_comp_cache.insert_or_assign(cc.token, std::move(entry));
    return &inserted.first->second;
}

std::vector<uint8_t> serialize_design_to_brp0(const Ptr<Design>& design, ExportTimings& timings) {
    using clock = std::chrono::steady_clock;
    g_xprof = ExtractProfile{};
    ensure_runtime_initialized();
    timings.threads = g_pool ? g_pool->thread_count() : 1;

    const auto t0 = clock::now();

    Ptr<Component> root = design->rootComponent();
    std::vector<CollectedComponent> comps;
    std::vector<CollectedNode> nodes;
    std::vector<std::string> errors;
    validate_and_collect_tree(root, comps, nodes, errors);

    const auto t1 = clock::now();
    timings.tree_ms = std::chrono::duration<double, std::milli>(t1 - t0).count();

    if (!errors.empty()) {
        std::ostringstream oss;
        oss << "Fusion design tree validation failed:\n\n";
        for (const std::string& e : errors) {
            oss << "• " << e << "\n";
        }
        throw std::runtime_error(oss.str());
    }

    std::vector<const brp0::CachedComponentData*> comp_entries(comps.size(), nullptr);
    for (size_t ci = 0; ci < comps.size(); ++ci) {
        if (comps[ci].is_leaf) {
            comp_entries[ci] = ensure_component_cached(comps[ci], timings);
        }
    }

    const auto te_emit0 = clock::now();

    // Stable storage for rare non-rigid proxy fallback bodies (deque preserves pointer stability)
    std::deque<brp0::CachedBodyData> proxy_storage;
    std::vector<brp0::ParallelBodyJob> body_jobs;
    body_jobs.reserve(nodes.size() + comps.size() * 2);

    // Pass 1: Queue 3D display bodies for each visible leaf occurrence (supports both proper & mirrored rigid!)
    for (size_t ni = 0; ni < nodes.size(); ++ni) {
        CollectedNode& node = nodes[ni];
        if (!node.is_leaf) continue;

        CollectedComponent& comp = comps[node.comp_idx];
        const uint32_t bflags = brp0::BRP0_BODY_FLAG_SOLID |
                                (comp.is_sheet_metal ? brp0::BRP0_BODY_FLAG_SHEET_METAL : 0u);
        const brp0::CachedComponentData* ce = comp_entries[node.comp_idx];
        const uint32_t bid = static_cast<uint32_t>(body_jobs.size());

        if (ce && ce->display_body.valid && node.xf.is_rigid) {
            const std::string& bname = ce->display_body.body_name.empty() ? node.occ_name : ce->display_body.body_name;
            body_jobs.push_back(brp0::ParallelBodyJob{
                &ce->display_body,
                node.xf,
                bname,
                node.comp_idx,
                static_cast<uint32_t>(ni),
                bflags
            });
        } else {
            // Non-uniformly scaled or sheared occurrence fallback (lazy proxy resolution)
            ++timings.proxy_fallbacks;
            const auto tp0 = clock::now();
            Ptr<BRepBody> pdisp, pflat;
            std::vector<Ptr<BRepBody>> psurfs;
            find_occ_proxy_bodies(node.occ_obj, pdisp, pflat, psurfs);
            if (!pdisp) continue;
            proxy_storage.push_back(extract_brep_body_cached(pdisp, MeshExtractPolicy::DisplaySmartLOD, true));
            timings.cold_ext_ms += std::chrono::duration<double, std::milli>(clock::now() - tp0).count();
            const brp0::CachedBodyData& pdata = proxy_storage.back();
            const std::string& bname = pdata.body_name.empty() ? node.occ_name : pdata.body_name;
            body_jobs.push_back(brp0::ParallelBodyJob{
                &pdata,
                brp0::RigidTransform::identity(),
                bname,
                node.comp_idx,
                static_cast<uint32_t>(ni),
                bflags
            });
        }
        node.display_body_id = bid;
        if (!comp.is_sheet_metal && comp.flat_body_id == brp0::U32_MAX_VAL) {
            comp.flat_body_id = bid;
        }
    }

    // Pass 2: Queue flat-only bodies (sheet-metal companion flat solid + score surfaces) per unique leaf component
    std::vector<brp0::BendRecord> bends;
    for (size_t ci = 0; ci < comps.size(); ++ci) {
        CollectedComponent& comp = comps[ci];
        if (!comp.is_leaf) continue;

        const brp0::CachedComponentData* ce = comp_entries[ci];
        const bool use_cache = (ce != nullptr && comp.has_first_xf && comp.first_xf.is_rigid);

        Ptr<BRepBody> lazy_pdisp, lazy_pflat;
        std::vector<Ptr<BRepBody>> lazy_psurfs;
        bool lazy_resolved = false;
        auto ensure_lazy_proxies = [&]() {
            if (!lazy_resolved) {
                lazy_resolved = true;
                find_occ_proxy_bodies(comp.first_occ, lazy_pdisp, lazy_pflat, lazy_psurfs);
            }
        };

        if (comp.is_sheet_metal && comp.nat_flat) {
            if (use_cache && ce->flat_body.valid) {
                if (ce->display_body.valid) collect_bends(comp, static_cast<uint32_t>(ci), ce->display_body, bends);
                comp.flat_body_id = static_cast<uint32_t>(body_jobs.size());
                body_jobs.push_back(brp0::ParallelBodyJob{
                    &ce->flat_body,
                    comp.first_xf,
                    comp.name + "_Flat",
                    static_cast<uint32_t>(ci),
                    brp0::U32_MAX_VAL,
                    brp0::BRP0_BODY_FLAG_SOLID | brp0::BRP0_BODY_FLAG_FLAT_ONLY
                });
            } else {
                ensure_lazy_proxies();
                if (lazy_pflat) {
                    ++timings.proxy_fallbacks;
                    const auto tp0 = clock::now();
                    proxy_storage.push_back(extract_brep_body_cached(lazy_pflat, MeshExtractPolicy::FlatOnlyNurbs, true));
                    timings.cold_ext_ms += std::chrono::duration<double, std::milli>(clock::now() - tp0).count();
                    comp.flat_body_id = static_cast<uint32_t>(body_jobs.size());
                    body_jobs.push_back(brp0::ParallelBodyJob{
                        &proxy_storage.back(),
                        brp0::RigidTransform::identity(),
                        comp.name + "_Flat",
                        static_cast<uint32_t>(ci),
                        brp0::U32_MAX_VAL,
                        brp0::BRP0_BODY_FLAG_SOLID | brp0::BRP0_BODY_FLAG_FLAT_ONLY
                    });
                }
            }
        }

        comp.score_body_start = static_cast<uint32_t>(body_jobs.size());
        if (use_cache && ce->score_bodies.size() == comp.nat_surfaces.size()) {
            for (size_t si = 0; si < ce->score_bodies.size(); ++si) {
                const std::string sname = ce->score_bodies[si].body_name.empty()
                    ? (comp.name + "_Score")
                    : ce->score_bodies[si].body_name;
                body_jobs.push_back(brp0::ParallelBodyJob{
                    &ce->score_bodies[si],
                    comp.first_xf,
                    sname,
                    static_cast<uint32_t>(ci),
                    brp0::U32_MAX_VAL,
                    brp0::BRP0_BODY_FLAG_SURFACE | brp0::BRP0_BODY_FLAG_FLAT_ONLY
                });
            }
        } else if (!comp.nat_surfaces.empty()) {
            ensure_lazy_proxies();
            for (const Ptr<BRepBody>& sb : lazy_psurfs) {
                ++timings.proxy_fallbacks;
                const auto tp0 = clock::now();
                proxy_storage.push_back(extract_brep_body_cached(sb, MeshExtractPolicy::None, true));
                timings.cold_ext_ms += std::chrono::duration<double, std::milli>(clock::now() - tp0).count();
                const brp0::CachedBodyData& pdata = proxy_storage.back();
                const std::string sname = pdata.body_name.empty() ? (comp.name + "_Score") : pdata.body_name;
                body_jobs.push_back(brp0::ParallelBodyJob{
                    &pdata,
                    brp0::RigidTransform::identity(),
                    sname,
                    static_cast<uint32_t>(ci),
                    brp0::U32_MAX_VAL,
                    brp0::BRP0_BODY_FLAG_SURFACE | brp0::BRP0_BODY_FLAG_FLAT_ONLY
                });
            }
        }
        comp.score_body_count = static_cast<uint32_t>(body_jobs.size()) - comp.score_body_start;
    }

    // Pass 3: Build component & node descriptors and run parallel direct-to-payload serializer
    std::vector<brp0::ParallelComponentDesc> comp_descs;
    comp_descs.reserve(comps.size());
    for (const CollectedComponent& comp : comps) {
        const uint32_t cflags =
            (comp.is_leaf ? brp0::BRP0_COMP_FLAG_LEAF : 0u) |
            (comp.is_sheet_metal ? brp0::BRP0_COMP_FLAG_SHEET_METAL : 0u);
        comp_descs.push_back(brp0::ParallelComponentDesc{
            comp.token,
            comp.name,
            comp.flat_body_id,
            comp.score_body_start,
            comp.score_body_count,
            comp.visible_qty,
            cflags
        });
    }

    std::vector<brp0::ParallelNodeDesc> node_descs;
    node_descs.reserve(nodes.size());
    for (const CollectedNode& node : nodes) {
        const uint32_t nflags = node.is_leaf ? brp0::BRP0_NODE_FLAG_LEAF : 0u;
        node_descs.push_back(brp0::ParallelNodeDesc{
            node.parent_idx,
            node.comp_idx,
            node.display_body_id,
            node.occ_name,
            node.depth,
            nflags
        });
    }

    std::vector<uint8_t> payload = brp0::serialize_jobs_parallel(
        body_jobs, comp_descs, node_descs, g_pool.get(), bends
    );

    timings.emit_ms = std::chrono::duration<double, std::milli>(clock::now() - te_emit0).count();
    return payload;
}

std::string format_extract_profile() {
    const ExtractProfile& p = g_xprof;
    const double total = p.body_ms[0] + p.body_ms[1] + p.body_ms[2];
    const double accounted = p.face_geom_ms + p.loops_ms + p.mesh_fetch_ms + p.mesh_read_ms + p.area_ms + p.bbox_ms;
    char buf[1024];
    std::snprintf(
        buf,
        sizeof(buf),
        "[Ply-Pilot C++] Extract profile: total=%.1f ms (display=%.1f/%zu bodies, flat=%.1f/%zu, surface=%.1f/%zu) | "
        "face_geom=%.1f loops=%.1f edges=%.1f mesh_fetch=%.1f mesh_read=%.1f area_local=%.1f "
        "area_api=%.1f/%zu calls bbox=%.1f other=%.1f | "
        "faces=%zu (planar=%zu) coedges=%zu edges=%zu meshes=%zu verts=%zu | "
        "miss: %zu absent/%zu stale, disk_cache=%zu entries loaded in %.1f ms",
        total,
        p.body_ms[2], p.bodies[2],
        p.body_ms[1], p.bodies[1],
        p.body_ms[0], p.bodies[0],
        p.face_geom_ms,
        p.loops_ms - p.edge_ms,
        p.edge_ms,
        p.mesh_fetch_ms,
        p.mesh_read_ms,
        p.area_ms - p.area_api_ms,
        p.area_api_ms, p.area_api_calls,
        p.bbox_ms,
        total - accounted,
        p.faces, p.planar_faces, p.coedges, p.edges, p.meshes, p.mesh_verts,
        p.miss_absent, p.miss_stale,
        p.disk_entries, p.disk_load_ms
    );
    return std::string(buf);
}

class SendExecuteHandler : public CommandEventHandler {
  public:
    void notify(const Ptr<CommandEventArgs>& eventArgs) override {
        (void)eventArgs;
        if (!g_app || !g_ui) return;
        try {
            Ptr<Design> design = g_app->activeProduct();
            if (!design) {
                g_ui->messageBox("No active Fusion 360 Design found.", CMD_NAME);
                return;
            }

            Ptr<Document> doc = g_app->activeDocument();
            const std::string design_name = (doc && !doc->name().empty()) ? doc->name() : "FusionDesign";
            const std::string url = get_server_url();

            ExportTimings timings;
            const auto t_start = std::chrono::steady_clock::now();
            const std::vector<uint8_t> payload = serialize_design_to_brp0(design, timings);

            const auto t_post0 = std::chrono::steady_clock::now();
            const brp0::HttpPostResult post = brp0::http_post_brp0_win32(
                payload.data(), payload.size(), url, design_name, 10000
            );
            const auto t_end = std::chrono::steady_clock::now();

            timings.post_ms = std::chrono::duration<double, std::milli>(t_end - t_post0).count();
            timings.total_ms = std::chrono::duration<double, std::milli>(t_end - t_start).count();

            // Persist newly extracted components to disk asynchronously after POST completes
            if (timings.cache_misses > 0) {
                schedule_async_cache_save();
            }

            if (!post.ok) {
                g_ui->messageBox("Ply-Pilot POST failed:\n" + post.error_msg, CMD_NAME);
                return;
            }

            char msg[640];
            std::snprintf(
                msg,
                sizeof(msg),
                "[Ply-Pilot C++] Sent '%s' (%zu bytes) in %.1f ms "
                "(tree=%.1f chk=%.1f cold=%.1f emit=%.1f post=%.1f | %zut, cache=%zu hit/%zu miss, proxy=%zu) -> %s",
                design_name.c_str(),
                payload.size(),
                timings.total_ms,
                timings.tree_ms,
                timings.cache_chk_ms,
                timings.cold_ext_ms,
                timings.emit_ms,
                timings.post_ms,
                timings.threads,
                timings.cache_hits,
                timings.cache_misses,
                timings.proxy_fallbacks,
                post.response_body.c_str()
            );
            Application::log(msg, InfoLogLevel, ConsoleLogType);
            Application::log(format_extract_profile(), InfoLogLevel, ConsoleLogType);
        } catch (const std::runtime_error& rerr) {
            g_ui->messageBox(rerr.what(), CMD_NAME + " - Export Blocked");
        } catch (const std::exception& ex) {
            g_ui->messageBox(std::string("Ply-Pilot export failed:\n") + ex.what(), CMD_NAME);
        }
    }
};

class SendCommandCreatedHandler : public CommandCreatedEventHandler {
  public:
    void notify(const Ptr<CommandCreatedEventArgs>& eventArgs) override {
        if (!eventArgs) return;
        Ptr<Command> cmd = eventArgs->command();
        if (!cmd) return;
        Ptr<CommandEvent> exec = cmd->execute();
        if (exec) exec->add(&on_exec_);
    }

  private:
    SendExecuteHandler on_exec_;
};

class ExportFileExecuteHandler : public CommandEventHandler {
  public:
    void notify(const Ptr<CommandEventArgs>& eventArgs) override {
        (void)eventArgs;
        if (!g_app || !g_ui) return;
        try {
            Ptr<Design> design = g_app->activeProduct();
            if (!design) {
                g_ui->messageBox("No active Fusion 360 Design found.", EXPORT_FILE_CMD_NAME);
                return;
            }

            Ptr<Document> doc = g_app->activeDocument();
            const std::string design_name = (doc && !doc->name().empty()) ? doc->name() : "FusionDesign";

            ExportTimings timings;
            const auto t_start = std::chrono::steady_clock::now();
            const std::vector<uint8_t> payload = serialize_design_to_brp0(design, timings);
            const auto t_ser = std::chrono::steady_clock::now();
            timings.total_ms = std::chrono::duration<double, std::milli>(t_ser - t_start).count();

            if (timings.cache_misses > 0) {
                schedule_async_cache_save();
            }

            Ptr<FileDialog> dlg = g_ui->createFileDialog();
            if (!dlg) return;
            dlg->isMultiSelectEnabled(false);
            dlg->title("Export Ply-Pilot BRP0 File");
            dlg->filter("Ply-Pilot BRP0 Files (*.brp0);;All Files (*.*)");
            dlg->filterIndex(0);
            dlg->initialFilename(sanitize_filename(design_name) + ".brp0");

            if (dlg->showSave() != DialogOK) return;

            const std::string out_path = dlg->filename();
            std::ofstream ofs(out_path, std::ios::binary | std::ios::trunc);
            if (!ofs) {
                g_ui->messageBox("Could not open output file:\n" + out_path, EXPORT_FILE_CMD_NAME);
                return;
            }
            ofs.write(reinterpret_cast<const char*>(payload.data()), static_cast<std::streamsize>(payload.size()));
            ofs.close();

            char msg[640];
            std::snprintf(
                msg,
                sizeof(msg),
                "[Ply-Pilot C++] Exported '%s' (%zu bytes) in %.1f ms "
                "(tree=%.1f chk=%.1f cold=%.1f emit=%.1f | %zut, cache=%zu hit/%zu miss, proxy=%zu) -> %s",
                design_name.c_str(),
                payload.size(),
                timings.total_ms,
                timings.tree_ms,
                timings.cache_chk_ms,
                timings.cold_ext_ms,
                timings.emit_ms,
                timings.threads,
                timings.cache_hits,
                timings.cache_misses,
                timings.proxy_fallbacks,
                out_path.c_str()
            );
            Application::log(msg, InfoLogLevel, ConsoleLogType);
            Application::log(format_extract_profile(), InfoLogLevel, ConsoleLogType);
            g_ui->messageBox(
                "Exported '" + design_name + "' (" + std::to_string(payload.size()) + " bytes) to:\n" + out_path,
                EXPORT_FILE_CMD_NAME
            );
        } catch (const std::runtime_error& rerr) {
            g_ui->messageBox(rerr.what(), EXPORT_FILE_CMD_NAME + " - Export Blocked");
        } catch (const std::exception& ex) {
            g_ui->messageBox(std::string("Ply-Pilot BRP0 export failed:\n") + ex.what(), EXPORT_FILE_CMD_NAME);
        }
    }
};

class ExportFileCommandCreatedHandler : public CommandCreatedEventHandler {
  public:
    void notify(const Ptr<CommandCreatedEventArgs>& eventArgs) override {
        if (!eventArgs) return;
        Ptr<Command> cmd = eventArgs->command();
        if (!cmd) return;
        Ptr<CommandEvent> exec = cmd->execute();
        if (exec) exec->add(&on_exec_);
    }

  private:
    ExportFileExecuteHandler on_exec_;
};

SendCommandCreatedHandler g_send_created;
ExportFileCommandCreatedHandler g_export_created;

bool register_button(
    const Ptr<UserInterface>& ui,
    const std::string& cmd_id,
    const std::string& cmd_name,
    const std::string& cmd_desc,
    CommandCreatedEventHandler* handler
) {
    Ptr<CommandDefinitions> defs = ui->commandDefinitions();
    if (!defs) return false;
    Ptr<CommandDefinition> def = defs->itemById(cmd_id);
    if (!def) {
        def = defs->addButtonDefinition(cmd_id, cmd_name, cmd_desc, "resources");
    }
    if (!def) return false;

    Ptr<CommandCreatedEvent> ev = def->commandCreated();
    if (!ev) return false;
    ev->add(handler);

    Ptr<ToolbarPanelList> panels = ui->allToolbarPanels();
    if (!panels) return false;
    Ptr<ToolbarPanel> panel = panels->itemById(PANEL_ID);
    if (panel) {
        Ptr<ToolbarControls> ctrls = panel->controls();
        if (ctrls && !ctrls->itemById(cmd_id)) {
            Ptr<CommandControl> ctrl = ctrls->addCommand(def);
            if (ctrl) ctrl->isVisible(true);
        }
    }
    return true;
}

void unregister_button(const Ptr<UserInterface>& ui, const std::string& cmd_id) {
    Ptr<ToolbarPanelList> panels = ui->allToolbarPanels();
    if (panels) {
        Ptr<ToolbarPanel> panel = panels->itemById(PANEL_ID);
        if (panel) {
            Ptr<ToolbarControls> ctrls = panel->controls();
            if (ctrls) {
                Ptr<ToolbarControl> ctrl = ctrls->itemById(cmd_id);
                if (ctrl) ctrl->deleteMe();
            }
        }
    }
    Ptr<CommandDefinitions> defs = ui->commandDefinitions();
    if (defs) {
        Ptr<CommandDefinition> def = defs->itemById(cmd_id);
        if (def) def->deleteMe();
    }
}

} // namespace

extern "C" XI_EXPORT bool run(const char* context) {
    (void)context;
    g_app = Application::get();
    if (!g_app) return false;
    g_ui = g_app->userInterface();
    if (!g_ui) return false;

    if (!register_button(g_ui, CMD_ID, CMD_NAME, CMD_DESC, &g_send_created)) {
        return false;
    }
    if (!register_button(g_ui, EXPORT_FILE_CMD_ID, EXPORT_FILE_CMD_NAME, EXPORT_FILE_CMD_DESC, &g_export_created)) {
        return false;
    }
    return true;
}

extern "C" XI_EXPORT bool stop(const char* context) {
    (void)context;
    join_cache_save_thread();
    if (g_pool) {
        g_pool->shutdown();
        g_pool.reset();
    }
    g_comp_cache.clear();
    g_disk_cache_loaded = false;
    g_matrix_layout = -1;
    if (!g_ui) return false;
    unregister_button(g_ui, CMD_ID);
    unregister_button(g_ui, EXPORT_FILE_CMD_ID);
    g_ui = nullptr;
    g_app = nullptr;
    return true;
}
