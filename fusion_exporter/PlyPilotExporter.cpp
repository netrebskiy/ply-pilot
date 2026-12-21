#include "brp0_format.h"
#include "hierarchy_select.h"
#include "make_flat.h"
#include "export_layout.h"

#include <Core/Application/Application.h>
#include <Core/Application/Camera.h>
#include <Core/Application/Document.h>
#include <Core/Application/DocumentEvents.h>
#include <Core/Application/MeasureManager.h>
#include <Core/Application/NamedValues.h>
#include <Core/Application/ObjectCollection.h>
#include <Core/Application/Product.h>
#include <Core/Application/ValueInput.h>
#include <Core/Application/Viewport.h>
#include <Core/Geometry/Arc3D.h>
#include <Core/Geometry/BoundingBox3D.h>
#include <Core/Geometry/Circle3D.h>
#include <Core/Geometry/Curve3D.h>
#include <Core/Geometry/Cylinder.h>
#include <Core/Geometry/Ellipse3D.h>
#include <Core/Geometry/EllipticalCylinder.h>
#include <Core/Geometry/EllipticalArc3D.h>
#include <Core/Geometry/Line3D.h>
#include <Core/Geometry/Matrix3D.h>
#include <Core/Geometry/NurbsCurve3D.h>
#include <Core/Geometry/OrientedBoundingBox3D.h>
#include <Core/Geometry/Plane.h>
#include <Core/Geometry/Point2D.h>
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
#include <Core/UserInterface/CommandInputs.h>
#include <Core/UserInterface/BoolValueCommandInput.h>
#include <Core/UserInterface/FileDialog.h>
#include <Core/UserInterface/InputChangedEvent.h>
#include <Core/UserInterface/InputChangedEventArgs.h>
#include <Core/UserInterface/InputChangedEventHandler.h>
#include <Core/UserInterface/Selection.h>
#include <Core/UserInterface/SelectionCommandInput.h>
#include <Core/UserInterface/Selections.h>
#include <Core/UserInterface/StringValueCommandInput.h>
#include <Core/UserInterface/ToolbarControl.h>
#include <Core/UserInterface/ToolbarControls.h>
#include <Core/UserInterface/ToolbarPanel.h>
#include <Core/UserInterface/ToolbarPanelList.h>
#include <Core/UserInterface/UserInterface.h>
#include <Core/UserInterface/ValueCommandInput.h>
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
#include <Fusion/BRep/TemporaryBRepManager.h>
#include <Fusion/Components/Component.h>
#include <Fusion/Components/Occurrence.h>
#include <Fusion/Components/OccurrenceList.h>
#include <Fusion/Components/Occurrences.h>
#include <Fusion/Features/BaseFeature.h>
#include <Fusion/Features/BaseFeatures.h>
#include <Fusion/Features/ExtrudeFeature.h>
#include <Fusion/Features/ExtrudeFeatures.h>
#include <Fusion/Features/Features.h>
#include <Fusion/Features/RemoveFeature.h>
#include <Fusion/Features/RemoveFeatures.h>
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
#include <map>
#include <memory>
#include <sstream>
#include <stdexcept>
#include <string>
#include <thread>
#include <unordered_map>
#include <unordered_set>
#include <vector>

#pragma comment(lib, "user32.lib")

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
const std::string MAKE_FLAT_ID = "PlyPilotMakeFlatCmd";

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

void collect_tree(
    const Ptr<Component>& root_comp,
    std::vector<CollectedComponent>& out_comps,
    std::vector<CollectedNode>& out_nodes,
    std::vector<std::string>& warnings
) {
    out_comps.clear();
    out_nodes.clear();
    warnings.clear();

    Ptr<BRepBodies> root_bodies = root_comp ? root_comp->bRepBodies() : nullptr;
    const size_t root_body_cnt = root_bodies ? root_bodies->count() : 0;
    if (root_body_cnt) {
        warnings.push_back("The root contains bodies. Check whether they belong in separate components.");
    }

    struct InspectedComponent {
        std::string token;
        std::string name;
        Ptr<Component> comp_obj;
        bool has_children = false;
        bool is_sheet_metal = false;
        ply::Layout layout = ply::Layout::Empty;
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

        Ptr<BRepBody> sheet_solid, reg_solid;
        if (!ic.has_children) {
            const bool bodies_folder_on = comp_obj->isBodiesFolderLightBulbOn();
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
        }
        ic.layout = ply::export_layout(ic.has_children, ic.sheet_solid_cnt, ic.reg_solid_cnt);
        if (ic.layout == ply::Layout::Leaf) {
            ic.is_sheet_metal = ic.sheet_solid_cnt == 1;
            ic.nat_disp = ic.is_sheet_metal ? sheet_solid : reg_solid;
            ic.nat_flat = reg_solid;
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

    // BRP0 assigns one display body per leaf. Give additional solids their
    // own leaves, sharing the native body between repeated occurrences.
    auto add_body_leaves = [&](const Ptr<Component>& owner, const Ptr<Occurrence>& occ,
                               uint32_t parent, uint32_t depth) {
        auto bodies = owner->bRepBodies();
        const auto xf = occ ? read_occ_transform(occ) : brp0::RigidTransform::identity();
        const auto start = out_nodes.size();
        for (size_t i = 0, n = bodies ? bodies->count() : 0; i < n; ++i) {
            auto body = bodies->item(i);
            if (!body || !body->isSolid()) continue;
            auto display = occ ? body->createForAssemblyContext(occ) : body;
            if (!display) throw std::runtime_error("Cannot resolve display body for " + owner->name());
            if (!display->isVisible()) continue;
            std::string token = body->entityToken();
            if (token.empty()) token = owner->entityToken() + "/" + std::to_string(i);
            auto& leaf = inspected["body:" + token];
            if (!leaf.nat_disp) {
                leaf.token = "body:" + token;
                leaf.name = body->name();
                if (leaf.name.empty()) leaf.name = "Body " + std::to_string(i + 1);
                leaf.comp_obj = owner;
                leaf.is_sheet_metal = body->isSheetMetal();
                leaf.nat_disp = body;
            }
            CollectedNode node;
            node.parent_idx = parent;
            node.comp_idx = ensure_out_comp(leaf, true, occ, xf);
            node.occ_name = leaf.name;
            node.depth = depth;
            node.is_leaf = true;
            node.occ_obj = occ;
            node.xf = xf;
            out_nodes.push_back(std::move(node));
        }
        return out_nodes.size() != start;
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
        if (ic.layout == ply::Layout::Empty) return false;

        std::string occ_name = occ->name();
        if (occ_name.empty()) occ_name = ic.name;
        if (occ_name.empty()) occ_name = "Occurrence";

        if (ic.layout == ply::Layout::Leaf) {
            // A hidden flat companion still belongs to its visible folded body.
            auto display = ic.nat_disp->createForAssemblyContext(occ);
            if (!display) throw std::runtime_error("Cannot resolve display body for " + occ_name);
            if (!display->isVisible()) return false;
        }

        if (ic.out_comp_idx == brp0::U32_MAX_VAL) {
            if (const char* warning = ply::flat_part_warning(ic.has_children, ic.body_cnt,
                                                             ic.sheet_solid_cnt, ic.reg_solid_cnt)) {
                const std::string path = path_prefix.empty() ? occ_name : path_prefix + "/" + occ_name;
                warnings.push_back("'" + path + "' " + warning);
            }
        }

        if (ic.layout == ply::Layout::Assembly) {
            const std::string full_path = path_prefix.empty() ? occ_name : (path_prefix + "/" + occ_name);
            Ptr<OccurrenceList> child_occs = occ->childOccurrences();
            const size_t child_cnt = child_occs ? child_occs->count() : 0;
            if (child_cnt == 0 && !ic.body_cnt) return false;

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

            bool kept_any = ic.body_cnt &&
                add_body_leaves(comp_obj, occ, asm_node_idx, depth + 1);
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

    if (root_body_cnt)
        add_body_leaves(root_comp, nullptr, brp0::U32_MAX_VAL, 0);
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

std::vector<uint8_t> serialize_design_to_brp0(const Ptr<Design>& design, ExportTimings& timings, bool validate_flat) {
    using clock = std::chrono::steady_clock;
    g_xprof = ExtractProfile{};
    ensure_runtime_initialized();
    timings.threads = g_pool ? g_pool->thread_count() : 1;

    const auto t0 = clock::now();

    Ptr<Component> root = design->rootComponent();
    std::vector<CollectedComponent> comps;
    std::vector<CollectedNode> nodes;
    std::vector<std::string> warnings;
    collect_tree(root, comps, nodes, warnings);
    if (nodes.empty()) throw std::runtime_error("No visible solid bodies to export.");

    const auto t1 = clock::now();
    timings.tree_ms = std::chrono::duration<double, std::milli>(t1 - t0).count();

    if (validate_flat && !warnings.empty()) {
        std::ostringstream oss;
        oss << "Check these parts before exporting:\n\n";
        constexpr size_t max_shown = 12;
        for (size_t i = 0; i < warnings.size() && i < max_shown; ++i) {
            oss << "- " << warnings[i] << "\n";
        }
        if (warnings.size() > max_shown) oss << "And " << warnings.size() - max_shown << " more.\n";
        oss << "\nContinue anyway?";
        if (g_ui->messageBox(oss.str(), "Validate flat parts", YesNoButtonType, WarningIconType) != DialogYes)
            return {};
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
            auto pdisp = node.occ_obj ? comp.nat_disp->createForAssemblyContext(node.occ_obj) : comp.nat_disp;
            if (!pdisp) throw std::runtime_error("Cannot resolve display body for " + node.occ_name);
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

// Keep the choice across Send and Export within the current Fusion session.
bool g_validate_flat = true;

void add_validation_option(const Ptr<Command>& command) {
    auto option = command->commandInputs()->addBoolValueInput(
        "validateFlat", "Validate flat parts", true, "", g_validate_flat);
    if (option) option->tooltip("Show possible flat part issues before sending or exporting. This setting only controls warnings.");
}

bool validation_option(const Ptr<CommandEventArgs>& args) {
    Ptr<BoolValueCommandInput> option = args->command()->commandInputs()->itemById("validateFlat");
    g_validate_flat = !option || option->value();
    return g_validate_flat;
}

class SendExecuteHandler : public CommandEventHandler {
  public:
    void notify(const Ptr<CommandEventArgs>& eventArgs) override {
        if (!eventArgs || !g_app || !g_ui) return;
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
            const std::vector<uint8_t> payload = serialize_design_to_brp0(design, timings, validation_option(eventArgs));
            if (payload.empty()) return;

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
        add_validation_option(cmd);
        Ptr<CommandEvent> exec = cmd->execute();
        if (exec) exec->add(&on_exec_);
    }

  private:
    SendExecuteHandler on_exec_;
};

class ExportFileExecuteHandler : public CommandEventHandler {
  public:
    void notify(const Ptr<CommandEventArgs>& eventArgs) override {
        if (!eventArgs || !g_app || !g_ui) return;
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
            const std::vector<uint8_t> payload = serialize_design_to_brp0(design, timings, validation_option(eventArgs));
            if (payload.empty()) return;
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
        add_validation_option(cmd);
        Ptr<CommandEvent> exec = cmd->execute();
        if (exec) exec->add(&on_exec_);
    }

  private:
    ExportFileExecuteHandler on_exec_;
};

SendCommandCreatedHandler g_send_created;
ExportFileCommandCreatedHandler g_export_created;

// Work in the owning component's coordinates. All Fusion lengths here are cm.
Ptr<BRepFace> flat_face(const Ptr<CommandInputs>& inputs) {
    Ptr<SelectionCommandInput> pick = inputs->itemById("face");
    if (!pick || pick->selectionCount() != 1) return nullptr;
    Ptr<Selection> selection = pick->selection(0);
    Ptr<BRepFace> face = selection ? selection->entity() : nullptr;
    if (!face || !face->isValid()) return nullptr;
    if (auto native = face->nativeObject()) return native;
    return face;
}

Ptr<Vector3D> face_normal(const Ptr<BRepFace>& face) {
    if (!face) return nullptr;
    Ptr<SurfaceEvaluator> evaluator = face->evaluator();
    Ptr<Vector3D> normal;
    if (!evaluator || !evaluator->getNormalAtPoint(face->pointOnFace(), normal) ||
        !normal || !normal->normalize()) return nullptr;
    return normal;
}

struct FlatFrame {
    Ptr<Plane> plane;
    Ptr<Vector3D> normal;
    double height = 0, offset = 0;

    bool measure(const Ptr<BRepBody>& body) {
        auto manager = g_app->measureManager();
        if (!manager || !plane || !normal || !body) return false;
        auto box = manager->getOrientedBoundingBox(body, plane->uDirection(), plane->vDirection());
        if (!box) return false;
        auto delta = plane->origin()->vectorTo(box->centerPoint());
        if (!delta) return false;
        height = box->height();
        offset = normal->dotProduct(delta);
        return true;
    }
};

// Collect the faces that occupy area in projection between the two skins.
// After extrusion, check the planar walls and bore axes in the same frame.
bool inspect_plate(const Ptr<BRepBody>& body, const FlatFrame& frame,
                   std::vector<Ptr<BRepFace>>* project) {
    using Role = plywood::PlaneRole;
    auto faces = body->faces();
    if (!faces) return false;
    const double depth = plywood::inward_depth(frame.height, frame.offset);
    bool has_front = false, has_back = false;
    for (size_t i = 0, n = faces->count(); i < n; ++i) {
        auto face = faces->item(i);
        if (!face) return false;
        auto surface = face->geometry();
        if (!surface) return false;
        if (Ptr<Plane> plane = surface) {
            auto normal = plane->normal();
            auto delta = plane->origin()->vectorTo(frame.plane->origin());
            if (!normal || !delta) return false;
            const double dot = normal->dotProduct(frame.normal);
            const Role role = plywood::plane_role(face->isParamReversed() ? -dot : dot,
                                                  delta->dotProduct(frame.normal), depth);
            if (role == Role::Front) has_front = true;
            if (role == Role::Back) has_back = true;
            if (role != Role::Project) continue;
        } else {
            Ptr<Vector3D> axis;
            if (Ptr<Cylinder> cylinder = surface) axis = cylinder->axis();
            else if (Ptr<EllipticalCylinder> ellipse = surface) axis = ellipse->axis();
            if (axis && plywood::straight_bore(axis->dotProduct(frame.normal))) continue;
            // An extruded spline has no cylinder axis to check.
            if (!axis && !project) continue;
        }
        if (!project) return false;
        project->push_back(face);
    }
    return has_front && has_back;
}

// Each surviving point must stay in material all the way to the back.
// Projecting the walls also clears the strip between offset hole mouths.
Ptr<BRepBody> flat_profile(const Ptr<BRepFace>& front, const FlatFrame& frame) {
    auto manager = TemporaryBRepManager::get();
    Ptr<BRepBody> walls = manager ? manager->copy(front->body()) : nullptr;
    std::vector<Ptr<BRepFace>> project;
    if (!walls || !inspect_plate(walls, frame, &project)) return nullptr;
    auto profile = manager->copy(front);
    if (!profile || project.empty()) return profile;

    // Keep only the boundaries with a nonzero footprint. Both operands of
    // the difference are planar sheets. The design is still untouched.
    if (!manager->deleteFaces(project, false)) return nullptr;
    auto kept = walls->faces();
    if (!kept || kept->count() != project.size()) return nullptr;
    bool approximate = false;
    auto cuts = manager->createProjectedBodyOutline(walls, frame.plane, plywood::tolerance_cm, approximate);
    if (!cuts || !manager->booleanOperation(profile, cuts, DifferenceBooleanType)) return nullptr;
    auto remaining = profile->faces();
    return remaining && remaining->count() == 1 ? profile : nullptr;
}

Ptr<BRepBody> add_flat_profile(const Ptr<Component>& owner, const Ptr<BRepBody>& sheet, bool parametric) {
    auto bodies = owner->bRepBodies();
    if (!bodies) return nullptr;
    if (!parametric) return bodies->add(sheet);
    auto bases = owner->features()->baseFeatures();
    Ptr<BaseFeature> base = bases ? bases->add() : nullptr;
    if (!base || !base->startEdit()) return nullptr;
    auto source = bodies->add(sheet, base);
    if (!base->finishEdit() || !source) return nullptr;
    // Outside base edit mode the source body is replaced by its result.
    auto result = base->bodies();
    return result && result->count() == 1 ? result->item(0) : nullptr;
}

const char* make_flat(const Ptr<CommandInputs>& inputs) {
    Ptr<Design> design = g_app->activeProduct();
    auto face = flat_face(inputs);
    Ptr<ValueCommandInput> stock = inputs->itemById("stock");
    if (!design || !face || !stock) return "Select one planar face of a solid.";
    const double depth = stock->value();
    if (!plywood::valid_depth(depth)) return "Thickness must exceed 0.2 mm.";
    auto body = face->body();
    if (!body || !body->isSolid() || body->isTransient() || body->isSheetMetal())
        return "Select a solid body that is not sheet metal.";
    auto owner = body->parentComponent();
    Ptr<Features> features = owner ? owner->features() : nullptr;
    if (!features) return "Cannot edit this component.";
    const std::string name = body->name();
    FlatFrame frame{face->geometry(), face_normal(face)};
    if (!frame.measure(body)) return "Cannot measure this body perpendicular to the face.";
    if (std::abs(frame.offset + frame.height * 0.5) > plywood::tolerance_cm)
        return "Select the outside face of the panel, above any recessed cuts.";
    auto footprint = flat_profile(face, frame);
    if (!footprint) return "Could not project the cuts into one connected piece. Check the opposite face is parallel and the cuts do not split the panel.";

    const bool parametric = design->designType() == ParametricDesignType;
    auto sheet = add_flat_profile(owner, footprint, parametric);
    Ptr<BRepFaces> profiles = sheet ? sheet->faces() : nullptr;
    if (!profiles || profiles->count() != 1) return "Could not create the common profile.";
    auto profile = profiles->item(0);
    auto normal = face_normal(profile);
    auto extrudes = features->extrudeFeatures();
    if (!normal || !extrudes) return "Could not determine the extrusion direction.";
    const double area = profile->area();
    const double distance = normal->dotProduct(frame.normal) > 0 ? -depth : depth;
    auto extrude = extrudes->addSimple(profile, ValueInput::createByReal(distance), NewBodyFeatureOperation);
    Ptr<BRepBodies> result = extrude ? extrude->bodies() : nullptr;
    Ptr<BRepBody> plate = result && result->count() == 1 ? result->item(0) : nullptr;
    if (!plate || !plate->isSolid() || !frame.measure(plate) ||
        !plywood::matches_plate(depth, frame.height, frame.offset, area, plate->volume()) ||
        !inspect_plate(plate, frame, nullptr))
        return "The common profile did not produce one inward solid at the requested thickness.";

    // Replace the original only after validation. The command rolls back all
    // features on failure, including the temporary profile and its extrusion.
    if (parametric) {
        auto remove = features->removeFeatures();
        if (!remove || !remove->add(sheet) || !remove->add(body)) return "Could not replace the original body.";
    } else if (!sheet->deleteMe() || !body->deleteMe()) return "Could not replace the original body.";
    if (owner == design->rootComponent()) {
        plate = plate->createComponent();
        if (!plate) return "Could not move the root body into a plywood component.";
    }
    if (!plate->name(name)) return "Could not restore the body name.";
    return nullptr;
}

void suggest_thickness(const Ptr<CommandInputs>& inputs) {
    auto face = flat_face(inputs);
    Ptr<ValueCommandInput> stock = inputs->itemById("stock");
    if (!face || !stock) return;
    FlatFrame frame{face->geometry(), face_normal(face)};
    const double depth = frame.measure(face->body()) ? plywood::inward_depth(frame.height, frame.offset) : 0;
    stock->value(plywood::valid_depth(depth) ? depth : 0);
}

class FlatChanged : public InputChangedEventHandler {
    void notify(const Ptr<InputChangedEventArgs>& args) override {
        if (args && args->input() && args->input()->id() == "face") suggest_thickness(args->inputs());
    }
};

class FlatActivated : public CommandEventHandler {
  public:
    bool first = true;
    void notify(const Ptr<CommandEventArgs>& args) override {
        // Preselection is populated after commandCreated. A resume after
        // navigation must not overwrite a thickness edited by the user.
        if (!first) return;
        first = false;
        suggest_thickness(args->command()->commandInputs());
    }
};

class FlatExecute : public CommandEventHandler {
    void notify(const Ptr<CommandEventArgs>& args) override {
        const char* error;
        try {
            error = make_flat(args->command()->commandInputs());
        } catch (...) {
            error = "Fusion could not rebuild this body.";
        }
        if (error) {
            args->executeFailedMessage(error);
            args->executeFailed(true);
        }
    }
};

class FlatCreated : public CommandCreatedEventHandler {
    FlatChanged changed;
    FlatActivated activated;
    FlatExecute execute;
    void notify(const Ptr<CommandCreatedEventArgs>& args) override {
        auto command = args->command();
        auto inputs = command->commandInputs();
        auto pick = inputs->addSelectionInput("face", "Face", "Select the planar face to keep in place");
        if (!pick) return;
        pick->addSelectionFilter(SelectionCommandInput::PlanarFaces);
        pick->setSelectionLimits(1, 1);
        auto stock = inputs->addValueInput("stock", "Thickness", "mm", ValueInput::createByReal(0));
        if (!stock) return;
        stock->minimumValue(plywood::min_depth_cm);
        stock->isMinimumInclusive(false);
        auto note = inputs->addStringValueInput("scope", "Replaces", "Body in all component instances");
        if (note) note->isReadOnly(true);
        command->okButtonText("Replace Body");
        activated.first = true;
        command->activate()->add(&activated);
        command->inputChanged()->add(&changed);
        command->execute()->add(&execute);
    }
};
FlatCreated g_flat_created;

// Keep proxies in their original assembly context, including repeated components.
Ptr<Base> hierarchy_parent(const Ptr<Base>& entity) {
    if (!entity || !entity->isValid()) return nullptr;
    if (Ptr<BRepFace> face = entity) return face->body();
    if (Ptr<BRepEdge> edge = entity) return edge->body();
    if (Ptr<BRepVertex> vertex = entity) return vertex->body();
    if (Ptr<BRepBody> body = entity) return body->assemblyContext();
    if (Ptr<Occurrence> occ = entity) return occ->assemblyContext();
    return nullptr;
}

Ptr<Base> hovered_geometry(const Ptr<Design>& design, const Ptr<Viewport>& view, const Ptr<Point2D>& pixel) {
    Ptr<Camera> camera = view->camera();
    Ptr<Point3D> point = view->viewToModelSpace(pixel);
    Ptr<Component> root = design->rootComponent();
    if (!camera || !point || !root) return nullptr;
    Ptr<Point3D> eye = camera->eye();
    Ptr<Point3D> target = camera->target();
    if (!eye || !target) return nullptr;

    Ptr<Point3D> origin = eye;
    Ptr<Vector3D> direction = eye->vectorTo(point);
    double width, height;
    const auto type = camera->cameraType();
    if (type == OrthographicCameraType ||
        (type == PerspectiveWithOrthoFacesCameraType && camera->getExtents(width, height))) {
        // viewToModelSpace returns an arbitrary depth. Start at the eye plane.
        Ptr<Vector3D> offset = target->vectorTo(eye);
        if (!offset || !direction || !offset->normalize() ||
            !offset->scaleBy(-direction->dotProduct(offset)) || !point->translateBy(offset)) return nullptr;
        origin = point;
        direction = eye->vectorTo(target);
    }
    if (!direction) return nullptr;
    Ptr<ObjectCollection> hits = root->findBRepUsingRay(origin, direction, BRepFaceEntityType);
    if (hits && hits->count()) return hits->item(0);
    // A highlighted silhouette edge can lie just outside the solid.
    Ptr<Point3D> a = view->viewToModelSpace(pixel);
    Ptr<Point3D> b = view->viewToModelSpace(Point2D::create(pixel->x() + 3, pixel->y()));
    if (!a || !b) return nullptr;
    hits = root->findBRepUsingRay(origin, direction, BRepEdgeEntityType, a->distanceTo(b));
    return hits && hits->count() ? hits->item(0) : nullptr;
}

using SelectionHistory = hierarchy::History<Ptr<Base>>;
using Entities = SelectionHistory::Selection;
using Action = hierarchy::Action;

// A native component has no instance path. Prefer the active copy, then a
// visible copy. A picked proxy always takes precedence over this fallback.
Ptr<Occurrence> component_occurrence(const Ptr<Design>& design, const Ptr<Component>& component) {
    Ptr<Occurrence> active = design->activeOccurrence();
    if (active && active->component() == component) return active;
    Ptr<Component> root = design->rootComponent();
    Ptr<OccurrenceList> copies = root ? root->allOccurrencesByComponent(component) : nullptr;
    if (!copies || !copies->count()) return nullptr;
    for (size_t i = 0, n = copies->count(); i < n; ++i) {
        Ptr<Occurrence> copy = copies->item(i);
        if (copy && copy->isVisible()) return copy;
    }
    return copies->item(0);
}

Ptr<Base> visual_target(const Ptr<Design>& design, const Ptr<Base>& item, Action action) {
    if (!item || !item->isValid()) return nullptr;
    if (Ptr<Occurrence> occ = item) return occ;
    if (Ptr<Component> component = item) {
        if (component == design->rootComponent()) return action == Action::Activate ? item : nullptr;
        return component_occurrence(design, component);
    }
    Ptr<Occurrence> context;
    if (Ptr<BRepFace> face = item) context = face->assemblyContext();
    else if (Ptr<BRepEdge> edge = item) context = edge->assemblyContext();
    else if (Ptr<BRepVertex> vertex = item) context = vertex->assemblyContext();
    if (context) return context;

    Ptr<BRepBody> body = item;
    if (!body) body = hierarchy_parent(item);
    if (!body) return nullptr;
    if (auto occ = body->assemblyContext()) return occ;
    auto owner = body->parentComponent();
    if (!owner) return nullptr;
    if (owner == design->rootComponent()) return body;
    return component_occurrence(design, owner);
}

Entities visual_targets(const Ptr<Design>& design, const Entities& selected, Action action) {
    Entities targets;
    std::unordered_set<Base*> seen;
    for (const auto& item : selected) {
        auto target = visual_target(design, item, action);
        if (target && seen.insert(target.get()).second) targets.push_back(target);
    }
    return targets;
}

struct VisualState {
    Entities hidden;
    Ptr<Occurrence> active, isolated;

    bool operator==(const VisualState& rhs) const {
        return active == rhs.active && isolated == rhs.isolated && hidden == rhs.hidden;
    }
};

using Views = hierarchy::VisualHistory<VisualState>;
std::map<Ptr<Design>, Views> g_views;

bool capture_view(const Ptr<Design>& design, Views& views) {
    Ptr<Component> root = design->rootComponent();
    Ptr<OccurrenceList> occurrences = root ? root->allOccurrences() : nullptr;
    Ptr<BRepBodies> bodies = root ? root->bRepBodies() : nullptr;
    if (!occurrences || !bodies) return false;
    VisualState state;
    state.active = design->activeOccurrence();
    for (size_t i = 0, n = occurrences->count(); i < n; ++i) {
        Ptr<Occurrence> occ = occurrences->item(i);
        if (!occ) return false;
        if (!occ->isLightBulbOn()) state.hidden.push_back(occ);
        if (!state.isolated && occ->isIsolated()) state.isolated = occ;
    }
    for (size_t i = 0, n = bodies->count(); i < n; ++i) {
        Ptr<BRepBody> body = bodies->item(i);
        if (!body) return false;
        if (!body->isLightBulbOn()) state.hidden.push_back(body);
    }
    std::sort(state.hidden.begin(), state.hidden.end());
    views.record(std::move(state));
    return true;
}

// Establish the baseline before the first shortcut, without polling Fusion.
class ViewDocumentHandler : public DocumentEventHandler {
  public:
    void notify(const Ptr<DocumentEventArgs>&) override {
        for (auto it = g_views.begin(); it != g_views.end();) {
            if (!it->first->isValid()) it = g_views.erase(it);
            else ++it;
        }
        Ptr<Design> design = g_app->activeProduct();
        if (design && design->isValid()) {
            Views& views = g_views[design];
            if (views.states.empty()) capture_view(design, views);
        }
    }
};
ViewDocumentHandler g_view_documents;

bool set_light(const Ptr<Base>& entity, bool on) {
    if (!entity->isValid()) return true; // Deleted since this view was recorded.
    if (Ptr<Occurrence> occ = entity) return occ->isLightBulbOn() == on || occ->isLightBulbOn(on);
    Ptr<BRepBody> body = entity;
    return body && (body->isLightBulbOn() == on || body->isLightBulbOn(on));
}

bool restore_view(const Ptr<Design>& design, const VisualState& from, const VisualState& to) {
    if (from.isolated && from.isolated->isValid() && from.isolated != to.isolated &&
        !from.isolated->isIsolated(false)) return false;
    if (from.active != to.active) {
        if (to.active && to.active->isValid()) {
            if (!to.active->activate()) return false;
        } else if (!design->activateRootComponent()) return false;
    }
    for (const auto& item : from.hidden) {
        if (!std::binary_search(to.hidden.begin(), to.hidden.end(), item) && !set_light(item, true)) return false;
    }
    for (const auto& item : to.hidden) if (!set_light(item, false)) return false;
    return !to.isolated || !to.isolated->isValid() || to.isolated->isIsolated() || to.isolated->isIsolated(true);
}

// Fusion can isolate only one occurrence natively. For groups, turn off
// unrelated branches at their first divergence, preserving child light bulbs.
void isolate_group(const Ptr<Component>& root, const Entities& targets) {
    std::unordered_set<Base*> keep, ancestors;
    for (const auto& item : targets) {
        keep.insert(item.get());
        Ptr<Occurrence> occ = item;
        if (occ) for (auto p = occ->assemblyContext(); p; p = p->assemblyContext()) ancestors.insert(p.get());
    }
    Ptr<OccurrenceList> all = root->allOccurrences();
    Ptr<BRepBodies> bodies = root->bRepBodies();
    if (!all || !bodies) return;
    for (size_t i = 0, n = all->count(); i < n; ++i) {
        Ptr<Occurrence> occ = all->item(i);
        if (!occ || keep.count(occ.get()) || ancestors.count(occ.get())) continue;
        Ptr<Occurrence> parent = occ->assemblyContext();
        if (!parent || (ancestors.count(parent.get()) && !keep.count(parent.get()))) set_light(occ, false);
    }
    for (size_t i = 0, n = bodies->count(); i < n; ++i) {
        Ptr<BRepBody> body = bodies->item(i);
        if (body && !keep.count(body.get())) set_light(body, false);
    }
}

void change_view(const Ptr<Design>& design, Action action, const Entities& targets, const VisualState& before) {
    Ptr<Occurrence> first;
    if (!targets.empty()) first = targets.front();
    if (action == Action::Activate || action == Action::ActivateIsolate) {
        if (!first) {
            if (action == Action::Activate && !targets.empty()) design->activateRootComponent();
            return;
        }
        if (first != before.active && !first->activate()) return;
        if (action == Action::Activate) return;
    }
    if (action == Action::Hide) {
        for (const auto& item : targets) set_light(item, false);
        return;
    }
    if (targets.empty() && action != Action::Show) return;
    if (before.isolated && !before.isolated->isIsolated(false)) return;
    if (targets.empty()) {
        for (const auto& item : before.hidden) set_light(item, true);
        return;
    }
    for (const auto& item : targets) {
        set_light(item, true);
        Ptr<Occurrence> occ = item;
        if (occ) for (auto p = occ->assemblyContext(); p; p = p->assemblyContext()) set_light(p, true);
    }
    if (action == Action::Show) return;
    if (first && targets.size() == 1) first->isIsolated(true);
    else isolate_group(design->rootComponent(), targets);
}

struct Proximity {
    struct Candidate { Ptr<Occurrence> occ; double distance2; };
    Entities seeds;
    std::vector<Candidate> candidates;
    double radius = 0;

    bool start(const Ptr<Design>& design, const Entities& targets) {
        hierarchy::Bounds origin{};
        std::unordered_set<Base*> selected;
        for (const auto& item : targets) {
            Ptr<Occurrence> occ = item;
            Ptr<BRepBody> body = item;
            Ptr<BoundingBox3D> box = occ ? occ->boundingBox() : body->boundingBox();
            if (!box) continue;
            hierarchy::Bounds bounds;
            pt_to_mm(box->minPoint(), bounds.lo);
            pt_to_mm(box->maxPoint(), bounds.hi);
            if (seeds.empty()) origin = bounds;
            else origin.include(bounds);
            seeds.push_back(item);
            selected.insert(item.get());
        }
        if (seeds.empty()) return false;
        radius = origin.initial_radius();
        Ptr<Component> root = design->rootComponent();
        Ptr<OccurrenceList> all = root ? root->allOccurrences() : nullptr;
        if (!all) return false;
        // Cache model-space distances once per hold. Assembly boxes would
        // select entire subtrees just because the sphere intersects a child.
        for (size_t i = 0, n = all->count(); i < n; ++i) {
            Ptr<Occurrence> occ = all->item(i);
            if (!occ || selected.count(occ.get()) || !occ->isVisible() || !occ->isSelectable()) continue;
            Ptr<OccurrenceList> children = occ->childOccurrences();
            if (children && children->count()) continue;
            Ptr<Occurrence> parent = occ->assemblyContext();
            while (parent && !selected.count(parent.get())) parent = parent->assemblyContext();
            if (parent) continue;
            Ptr<BoundingBox3D> box = occ->boundingBox();
            if (!box) continue;
            hierarchy::Bounds bounds;
            pt_to_mm(box->minPoint(), bounds.lo);
            pt_to_mm(box->maxPoint(), bounds.hi);
            candidates.push_back({occ, origin.distance_squared(bounds)});
        }
        return true;
    }

    Entities select(int steps) {
        const double previous = radius;
        radius = hierarchy::adjust_radius(previous, steps);
        if (steps && std::none_of(candidates.begin(), candidates.end(), [&](const Candidate& c) {
                return (c.distance2 <= previous * previous) != (c.distance2 <= radius * radius);
            })) return {};
        Entities next = seeds;
        for (const auto& c : candidates) if (c.distance2 <= radius * radius) next.push_back(c.occ);
        return next;
    }
};

HHOOK g_input_hook = nullptr;
HHOOK g_activation_hook = nullptr;
UINT_PTR g_prefix_timer = 0;
hierarchy::Shortcut g_shortcut;
struct ShortcutHold {
    SelectionHistory history;
    Ptr<Design> design;
    HWND window = nullptr;
    Proximity proximity;
    bool view_captured = false;
};
std::shared_ptr<ShortcutHold> g_hold;

bool run_shortcut(ShortcutHold& hold, Action action, int steps,
                  const Ptr<Viewport>& view, const Ptr<Point2D>& pixel) {
    auto design = hold.design;
    if (action == Action::SketchLine || action == Action::MakeFlat) {
        Ptr<CommandDefinitions> defs = g_ui->commandDefinitions();
        const std::string id = action == Action::MakeFlat ? MAKE_FLAT_ID : "DrawPolyline";
        Ptr<CommandDefinition> def = defs ? defs->itemById(id) : nullptr;
        if (!def || !def->execute()) {
            Application::log("[Ply-Pilot] Command unavailable: " + id, ErrorLogLevel, ConsoleLogType);
            return false;
        }
        return true;
    }
    if (action == Action::History) {
        Views& views = g_views[design];
        if (!hold.view_captured && !capture_view(design, views)) return false;
        hold.view_captured = true;
        views.scroll(steps, [&](const VisualState& from, const VisualState& to) {
            if (restore_view(design, from, to)) return true;
            restore_view(design, to, from);
            return false;
        });
        return true;
    }
    Ptr<Selections> selections = g_ui->activeSelections();
    if (!selections) return false;
    auto hover = [&]() -> Ptr<Base> { return pixel ? hovered_geometry(design, view, pixel) : nullptr; };
    auto targets = [&]() {
        Ptr<ObjectCollection> objects = selections->all();
        Entities items = objects ? objects->asArray() : Entities{};
        if (items.empty() && pixel && selections->count() == 0 && action != Action::Show) {
            if (auto hit = hover()) items.push_back(hit);
        }
        return visual_targets(design, items, action);
    };
    if (action != Action::Hierarchy && action != Action::Proximity) {
        const Entities items = targets();
        if (items.empty() && (action != Action::Show || selections->count())) return false;
        Views& views = g_views[design];
        if (!capture_view(design, views)) return false;
        change_view(design, action, items, views.states[views.cursor]);
        capture_view(design, views);
        return true;
    }
    const int count = action == Action::Proximity ? 1 : std::abs(steps);
    for (int i = 0; i < count; ++i) {
        Ptr<ObjectCollection> before = selections->all();
        if (!before) break;
        auto apply = [&](const SelectionHistory::Selection& next) {
            for (const auto& entity : next) if (!entity || !entity->isValid()) return false;
            Ptr<ObjectCollection> objects = ObjectCollection::createWithArray(next);
            if (!objects) return false;
            if (selections->all(objects) && selections->count() == next.size()) return true;
            selections->all(before);
            return false;
        };
        if (action == Action::Proximity) {
            Proximity& proximity = hold.proximity;
            if (proximity.seeds.empty() && !proximity.start(design, targets())) return false;
            const double previous = proximity.radius;
            const Entities next = proximity.select(steps);
            if (!next.empty() && !apply(next)) proximity.radius = previous;
        } else if (!hold.history.step(steps > 0, before->asArray(), hierarchy_parent, hover, apply)) break;
    }
    return true; // Consume even at the ends of the path so Fusion doesn't zoom.
}

// Win32 reserves bits 25-28 of key lParam. Strip our marker before the
// original window sees the event, so a returned Q cannot arm QW again.
constexpr LPARAM replay_flag = 1L << 25;

void stop_prefix_timer() {
    if (g_prefix_timer) KillTimer(nullptr, g_prefix_timer);
    g_prefix_timer = 0;
}

HWND shortcut_window() {
    GUITHREADINFO info{sizeof(GUITHREADINFO)};
    if (!GetGUIThreadInfo(GetCurrentThreadId(), &info) || !info.hwndFocus ||
        info.hwndMenuOwner || info.hwndCaret == info.hwndFocus) return nullptr;
    HWND root = GetAncestor(info.hwndFocus, GA_ROOT);
    if (!root || root != GetForegroundWindow() || GetAncestor(root, GA_ROOTOWNER) != root) return nullptr;
    wchar_t name[96]{};
    GetClassNameW(info.hwndFocus, name, 96);
    if (!_wcsicmp(name, L"Edit") || !_wcsnicmp(name, L"RichEdit", 8) ||
        !_wcsnicmp(name, L"Chrome_RenderWidgetHost", 23)) return nullptr;
    return root;
}

bool shortcut_modifier() {
    return GetKeyState(VK_CONTROL) < 0 || GetKeyState(VK_MENU) < 0 ||
           GetKeyState(VK_LWIN) < 0 || GetKeyState(VK_RWIN) < 0;
}

bool return_key(const MSG& msg) {
    // A late replay under Ctrl could turn a spare W into Close Document.
    if (!msg.hwnd || msg.hwnd != GetFocus() || !shortcut_window() ||
        shortcut_modifier() || GetKeyState(VK_SHIFT) < 0) return false;
    return PostMessageW(msg.hwnd, msg.message, msg.wParam, msg.lParam | replay_flag) != 0;
}

// Activation changes are sent directly and never reach WH_GETMESSAGE.
// Forget incomplete chords on Alt-Tab, even if the release goes to another app.
LRESULT CALLBACK activation_hook(int code, WPARAM action, LPARAM data) {
    if (code == HC_ACTION) {
        const auto& msg = *reinterpret_cast<const CWPSTRUCT*>(data);
        if (msg.message == WM_ACTIVATEAPP && !msg.wParam) {
            stop_prefix_timer();
            g_shortcut = {};
        }
    }
    return CallNextHookEx(nullptr, code, action, data);
}

bool filter_shortcut(MSG& msg) {
    if (g_prefix_timer && msg.message == WM_TIMER && !msg.hwnd && msg.wParam == g_prefix_timer) {
        stop_prefix_timer();
        if (g_shortcut.waiting()) g_shortcut.cancel(return_key);
        g_hold.reset();
        return true;
    }
    const bool key = msg.message == WM_KEYDOWN || msg.message == WM_KEYUP ||
                     msg.message == WM_SYSKEYDOWN || msg.message == WM_SYSKEYUP;
    if (key && (msg.lParam & replay_flag)) {
        msg.lParam &= ~replay_flag;
        return false;
    }
    if (!key && msg.message != WM_MOUSEWHEEL && msg.message != WM_LBUTTONDOWN &&
        msg.message != WM_RBUTTONDOWN && msg.message != WM_MBUTTONDOWN) return false;
    if (g_shortcut.mode == Action::None &&
        !(key && msg.wParam < 256 && g_shortcut.owned[msg.wParam]) &&
        (msg.message != WM_KEYDOWN || (msg.wParam != 'W' && msg.wParam != 'V' && msg.wParam != 'Q'))) return false;

    auto begin = [&]() {
        HWND window = shortcut_window();
        if (!window || g_ui->activeCommand() == MAKE_FLAT_ID) return false;
        Ptr<Design> design = g_app->activeProduct();
        if (!design) return false;
        g_hold = std::make_shared<ShortcutHold>();
        g_hold->design = design;
        g_hold->window = window;
        return true;
    };
    Ptr<Viewport> view;
    Ptr<Point2D> pixel;
    Action pending = Action::None;
    int steps = 0;
    auto accept = [&](Action action, int delta) {
        if (!g_hold || shortcut_window() != g_hold->window ||
            g_ui->activeCommand() == MAKE_FLAT_ID) return false;
        Ptr<Design> design = g_app->activeProduct();
        if (!design || design != g_hold->design) return false;
        view = g_app->activeViewport();
        if (!view) return false;
        // The pointer matters only for a pick or wheel gesture. Browser
        // selections and command chords work across Fusion's child windows.
        if (GetAncestor(WindowFromPoint(msg.pt), GA_ROOT) == g_hold->window) {
            pixel = view->screenToView(Point2D::create(msg.pt.x, msg.pt.y));
            if (pixel && (pixel->x() < 0 || pixel->y() < 0 ||
                          pixel->x() >= view->width() || pixel->y() >= view->height())) pixel = nullptr;
        }
        if (msg.message == WM_MOUSEWHEEL && !pixel) return false;
        if (msg.message != WM_MOUSEWHEEL || delta) pending = action;
        steps = delta;
        return true;
    };
    // GetKeyState follows the UI queue. A physical release that is still
    // queued behind this wheel event must not turn a gesture into zoom.
    const bool held = g_shortcut.primary && GetKeyState(static_cast<int>(g_shortcut.primary)) < 0;
    bool returned = false;
    auto replay = [&](const MSG& input) {
        const bool sent = return_key(input);
        returned |= sent;
        return sent;
    };
    const MSG prefix = g_shortcut.prefix, release = g_shortcut.release;
    bool handled = g_shortcut.filter(msg, GetKeyState(VK_SHIFT) < 0, shortcut_modifier(), held, begin, accept, replay);
    if (!g_shortcut.waiting()) stop_prefix_timer();
    else if (!g_prefix_timer) {
        g_prefix_timer = SetTimer(nullptr, 0, hierarchy::Shortcut::timeout_ms, nullptr);
        if (!g_prefix_timer) g_shortcut.cancel(replay);
    }

    // Commit key ownership before calling Fusion. SDK calls can pump nested
    // messages, including key-up and the beginning of a different hold.
    auto hold = g_hold;
    if (g_shortcut.mode == Action::None) g_hold.reset();
    if (pending != Action::None && (!hold || !run_shortcut(*hold, pending, steps, view, pixel))) {
        if (g_hold == hold) {
            g_shortcut.cancel(replay);
            g_hold.reset();
        }
        if (prefix.message) {
            const bool sent = replay(prefix);
            if (release.message) replay(release);
            else if (sent) g_shortcut.owned[prefix.wParam] = false;
        }
        if (key && msg.wParam < 256) g_shortcut.owned[msg.wParam] = false;
        handled = false;
    }
    // Place an unmatched suffix behind its prefix in the native queue.
    if (returned && !handled && msg.message == WM_KEYDOWN) return return_key(msg);
    return handled;
}

LRESULT CALLBACK input_hook(int code, WPARAM action, LPARAM data) {
    if (code == HC_ACTION && action == PM_REMOVE) {
        MSG& msg = *reinterpret_cast<MSG*>(data);
        try {
            if (filter_shortcut(msg)) msg.message = WM_NULL;
        } catch (...) {
            stop_prefix_timer();
            g_shortcut = {};
            g_hold.reset();
            OutputDebugStringW(L"[Ply-Pilot] Shortcut failed, input state reset.\n");
        }
    }
    return CallNextHookEx(nullptr, code, action, data);
}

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
    if (!register_button(g_ui, MAKE_FLAT_ID, "Make Flat (Ply-Pilot)",
        "Straighten holes and edges perpendicular to the chosen face, clearing the full width of angled cuts (VF).",
        &g_flat_created)) {
        unregister_button(g_ui, MAKE_FLAT_ID);
        unregister_button(g_ui, EXPORT_FILE_CMD_ID);
        unregister_button(g_ui, CMD_ID);
        return false;
    }
    g_activation_hook = SetWindowsHookExW(WH_CALLWNDPROC, activation_hook, nullptr, GetCurrentThreadId());
    if (g_activation_hook) g_input_hook = SetWindowsHookExW(WH_GETMESSAGE, input_hook, nullptr, GetCurrentThreadId());
    if (!g_input_hook) {
        if (g_activation_hook) UnhookWindowsHookEx(g_activation_hook);
        g_activation_hook = nullptr;
        Application::log("[Ply-Pilot] Could not enable canvas shortcuts.", ErrorLogLevel, ConsoleLogType);
        unregister_button(g_ui, MAKE_FLAT_ID);
        unregister_button(g_ui, EXPORT_FILE_CMD_ID);
        unregister_button(g_ui, CMD_ID);
        return false;
    } else {
        if (auto event = g_app->documentActivated()) event->add(&g_view_documents);
        if (auto event = g_app->documentClosed()) event->add(&g_view_documents);
        g_view_documents.notify(nullptr);
    }
    return true;
}

extern "C" XI_EXPORT bool stop(const char* context) {
    (void)context;
    stop_prefix_timer();
    if (g_activation_hook) UnhookWindowsHookEx(g_activation_hook);
    g_activation_hook = nullptr;
    if (g_input_hook) {
        UnhookWindowsHookEx(g_input_hook);
        if (auto event = g_app->documentActivated()) event->remove(&g_view_documents);
        if (auto event = g_app->documentClosed()) event->remove(&g_view_documents);
    }
    g_views.clear();
    g_input_hook = nullptr;
    g_shortcut = {};
    g_hold = {};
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
    unregister_button(g_ui, MAKE_FLAT_ID);
    g_ui = nullptr;
    g_app = nullptr;
    return true;
}
