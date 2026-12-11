#pragma once

#include <algorithm>
#include <atomic>
#include <cmath>
#include <condition_variable>
#include <cstddef>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <fstream>
#include <functional>
#include <limits>
#include <mutex>
#include <string>
#include <thread>
#include <unordered_map>
#include <vector>

#ifdef _WIN32
#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
#ifndef NOMINMAX
#define NOMINMAX
#endif
#include <winsock2.h>
#include <ws2tcpip.h>
#include <windows.h>
#endif

namespace brp0 {

constexpr uint32_t BRP0_MAGIC = 0x30505242u; // "BRP0" little-endian
constexpr uint32_t BRP0_VERSION = 2u;
constexpr uint32_t U32_MAX_VAL = 0xFFFFFFFFu;

constexpr double CM_TO_MM = 10.0;
constexpr double CM2_TO_MM2 = 100.0;

constexpr const char* DEFAULT_SERVER_URL = "http://127.0.0.1:18490/api/design";

constexpr uint32_t BRP0_COMP_FLAG_LEAF = 1u << 0;
constexpr uint32_t BRP0_COMP_FLAG_SHEET_METAL = 1u << 1;

constexpr uint32_t BRP0_NODE_FLAG_ROOT = 1u << 0;
constexpr uint32_t BRP0_NODE_FLAG_LEAF = 1u << 1;

constexpr uint32_t BRP0_BODY_FLAG_SOLID = 1u << 0;
constexpr uint32_t BRP0_BODY_FLAG_SHEET_METAL = 1u << 1;
constexpr uint32_t BRP0_BODY_FLAG_SURFACE = 1u << 2;
constexpr uint32_t BRP0_BODY_FLAG_FLAT_ONLY = 1u << 3;

constexpr uint32_t SURFACE_PLANE = 0u;
constexpr uint32_t SURFACE_CYLINDER = 1u;
constexpr uint32_t SURFACE_CONE = 2u;
constexpr uint32_t SURFACE_SPHERE = 3u;
constexpr uint32_t SURFACE_TORUS = 4u;
constexpr uint32_t SURFACE_NURBS = 5u;
constexpr uint32_t SURFACE_OTHER = 6u;

constexpr uint32_t CURVE_LINE = 0u;
constexpr uint32_t CURVE_ARC = 1u;
constexpr uint32_t CURVE_CIRCLE = 2u;
constexpr uint32_t CURVE_ELLIPSE = 3u;
constexpr uint32_t CURVE_NURBS = 4u;

struct alignas(8) BRP0_Header {
    uint32_t magic;
    uint32_t version;
    uint64_t total_bytes;
    uint64_t components_offset;
    uint64_t nodes_offset;
    uint64_t bodies_offset;
    uint64_t faces_offset;
    uint64_t loops_offset;
    uint64_t coedges_offset;
    uint64_t edges_offset;
    uint64_t nurbs_ctrl_offset;
    uint64_t nurbs_knot_offset;
    uint64_t mesh_verts_offset;
    uint64_t mesh_idxs_offset;
    uint64_t strings_offset;
    uint32_t flags;
    uint32_t component_count;
    uint32_t node_count;
    uint32_t body_count;
    uint32_t face_count;
    uint32_t loop_count;
    uint32_t coedge_count;
    uint32_t edge_count;
    uint32_t nurbs_ctrl_count;
    uint32_t nurbs_knot_count;
    uint32_t mesh_vert_count;
    uint32_t mesh_index_count;
    uint32_t strings_bytes;
    uint32_t _pad0;
};

struct alignas(8) BRP0_Component {
    uint32_t token_offset;
    uint32_t token_len;
    uint32_t name_offset;
    uint32_t name_len;
    uint32_t flat_body_id;
    uint32_t score_body_start;
    uint32_t score_body_count;
    uint32_t visible_qty;
    uint32_t flags;
    uint32_t _pad0;
};

struct alignas(8) BRP0_Node {
    uint32_t parent_node;
    uint32_t component_idx;
    uint32_t display_body_id;
    uint32_t name_offset;
    uint32_t name_len;
    uint32_t depth;
    uint32_t flags;
    uint32_t _pad0;
};

struct alignas(8) BRP0_Body {
    double bbox_min[3];
    double bbox_max[3];
    uint32_t face_start;
    uint32_t face_count;
    uint32_t name_offset;
    uint32_t name_len;
    uint32_t body_id;
    uint32_t component_idx;
    uint32_t node_idx;
    uint32_t flags;
};

struct alignas(8) BRP0_Face {
    double origin[3];
    double normal[3];
    double u_axis[3];
    double v_axis[3];
    double area;
    uint32_t body_id;
    uint32_t loop_start;
    uint32_t loop_count;
    uint32_t surface_type;
    uint32_t mesh_index_start;
    uint32_t mesh_index_count;
    uint32_t flags;
    uint32_t _pad0;
};

struct alignas(8) BRP0_Loop {
    uint32_t face_id;
    uint32_t coedge_start;
    uint32_t coedge_count;
    uint32_t is_outer;
};

struct alignas(8) BRP0_CoEdge {
    uint32_t edge_id;
    uint32_t loop_id;
    uint32_t is_opposed_to_edge;
    uint32_t _pad0;
};

struct alignas(8) BRP0_Edge {
    double p0[3];
    double p1[3];
    double p2[3];
    double radius;
    double minor_radius;
    double start_angle;
    double end_angle;
    uint32_t curve_type;
    uint32_t nurbs_degree;
    uint32_t nurbs_ctrl_start;
    uint32_t nurbs_ctrl_count;
    uint32_t nurbs_knot_start;
    uint32_t nurbs_knot_count;
    uint32_t flags;
    uint32_t _pad0;
};

struct alignas(8) BRP0_Nurbs_Ctrl {
    double pos[3];
    double weight;
};

struct alignas(8) BRP0_Mesh_Vertex {
    float pos[3];
    float normal[3];
    uint32_t face_id;
    uint32_t body_id;
};

static_assert(sizeof(BRP0_Header) == 168 && alignof(BRP0_Header) == 8, "BRP0_Header layout mismatch");
static_assert(sizeof(BRP0_Component) == 40 && alignof(BRP0_Component) == 8, "BRP0_Component layout mismatch");
static_assert(sizeof(BRP0_Node) == 32 && alignof(BRP0_Node) == 8, "BRP0_Node layout mismatch");
static_assert(sizeof(BRP0_Body) == 80 && alignof(BRP0_Body) == 8, "BRP0_Body layout mismatch");
static_assert(sizeof(BRP0_Face) == 136 && alignof(BRP0_Face) == 8, "BRP0_Face layout mismatch");
static_assert(sizeof(BRP0_Loop) == 16 && alignof(BRP0_Loop) == 8, "BRP0_Loop layout mismatch");
static_assert(sizeof(BRP0_CoEdge) == 16 && alignof(BRP0_CoEdge) == 8, "BRP0_CoEdge layout mismatch");
static_assert(sizeof(BRP0_Edge) == 136 && alignof(BRP0_Edge) == 8, "BRP0_Edge layout mismatch");
static_assert(sizeof(BRP0_Nurbs_Ctrl) == 32 && alignof(BRP0_Nurbs_Ctrl) == 8, "BRP0_Nurbs_Ctrl layout mismatch");
static_assert(sizeof(BRP0_Mesh_Vertex) == 32 && alignof(BRP0_Mesh_Vertex) == 8, "BRP0_Mesh_Vertex layout mismatch");

inline uint64_t align_up_8(uint64_t n) {
    return (n + 7ull) & ~7ull;
}

struct BRP0Builder {
    std::vector<BRP0_Component> components;
    std::vector<BRP0_Node> nodes;
    std::vector<BRP0_Body> bodies;
    std::vector<BRP0_Face> faces;
    std::vector<BRP0_Loop> loops;
    std::vector<BRP0_CoEdge> coedges;
    std::vector<BRP0_Edge> edges;
    std::vector<BRP0_Nurbs_Ctrl> nurbs_ctrls;
    std::vector<double> nurbs_knots;
    std::vector<BRP0_Mesh_Vertex> mesh_verts;
    std::vector<uint32_t> mesh_indices;
    std::vector<char> strings;

    void add_string(const std::string& text, uint32_t& out_offset, uint32_t& out_len) {
        out_offset = static_cast<uint32_t>(strings.size());
        out_len = static_cast<uint32_t>(text.size());
        if (!text.empty()) {
            strings.insert(strings.end(), text.data(), text.data() + text.size());
        }
    }

    uint32_t add_component(
        const std::string& token,
        const std::string& name,
        uint32_t flat_body_id = U32_MAX_VAL,
        uint32_t score_body_start = 0,
        uint32_t score_body_count = 0,
        uint32_t visible_qty = 1,
        uint32_t flags = 0
    ) {
        uint32_t tok_off = 0, tok_len = 0, name_off = 0, name_len = 0;
        add_string(token, tok_off, tok_len);
        add_string(name, name_off, name_len);
        uint32_t idx = static_cast<uint32_t>(components.size());
        BRP0_Component c{};
        c.token_offset = tok_off;
        c.token_len = tok_len;
        c.name_offset = name_off;
        c.name_len = name_len;
        c.flat_body_id = flat_body_id;
        c.score_body_start = score_body_start;
        c.score_body_count = score_body_count;
        c.visible_qty = visible_qty;
        c.flags = flags;
        components.push_back(c);
        return idx;
    }

    uint32_t add_node(
        uint32_t parent_node,
        uint32_t component_idx,
        uint32_t display_body_id,
        const std::string& name,
        uint32_t depth,
        uint32_t flags = 0
    ) {
        uint32_t name_off = 0, name_len = 0;
        add_string(name, name_off, name_len);
        uint32_t idx = static_cast<uint32_t>(nodes.size());
        BRP0_Node n{};
        n.parent_node = parent_node;
        n.component_idx = component_idx;
        n.display_body_id = display_body_id;
        n.name_offset = name_off;
        n.name_len = name_len;
        n.depth = depth;
        n.flags = flags;
        nodes.push_back(n);
        return idx;
    }

    uint32_t add_body(
        const double bbox_min[3],
        const double bbox_max[3],
        uint32_t face_start,
        uint32_t face_count,
        const std::string& name,
        uint32_t body_id,
        uint32_t component_idx = U32_MAX_VAL,
        uint32_t node_idx = U32_MAX_VAL,
        uint32_t flags = BRP0_BODY_FLAG_SOLID
    ) {
        uint32_t name_off = 0, name_len = 0;
        add_string(name, name_off, name_len);
        uint32_t idx = static_cast<uint32_t>(bodies.size());
        BRP0_Body b{};
        std::memcpy(b.bbox_min, bbox_min, sizeof(b.bbox_min));
        std::memcpy(b.bbox_max, bbox_max, sizeof(b.bbox_max));
        b.face_start = face_start;
        b.face_count = face_count;
        b.name_offset = name_off;
        b.name_len = name_len;
        b.body_id = body_id;
        b.component_idx = component_idx;
        b.node_idx = node_idx;
        b.flags = flags;
        bodies.push_back(b);
        return idx;
    }

    std::vector<uint8_t> serialize() const {
        uint64_t cursor = align_up_8(sizeof(BRP0_Header));

        const uint64_t comps_bytes = components.size() * sizeof(BRP0_Component);
        const uint64_t nodes_bytes = nodes.size() * sizeof(BRP0_Node);
        const uint64_t bodies_bytes = bodies.size() * sizeof(BRP0_Body);
        const uint64_t faces_bytes = faces.size() * sizeof(BRP0_Face);
        const uint64_t loops_bytes = loops.size() * sizeof(BRP0_Loop);
        const uint64_t coedges_bytes = coedges.size() * sizeof(BRP0_CoEdge);
        const uint64_t edges_bytes = edges.size() * sizeof(BRP0_Edge);
        const uint64_t ctrls_bytes = nurbs_ctrls.size() * sizeof(BRP0_Nurbs_Ctrl);
        const uint64_t knots_bytes = nurbs_knots.size() * sizeof(double);
        const uint64_t mverts_bytes = mesh_verts.size() * sizeof(BRP0_Mesh_Vertex);
        const uint64_t midxs_bytes = mesh_indices.size() * sizeof(uint32_t);
        const uint64_t strs_bytes = strings.size();

        const uint64_t comps_off = cursor; cursor = align_up_8(cursor + comps_bytes);
        const uint64_t nodes_off = cursor; cursor = align_up_8(cursor + nodes_bytes);
        const uint64_t bodies_off = cursor; cursor = align_up_8(cursor + bodies_bytes);
        const uint64_t faces_off = cursor; cursor = align_up_8(cursor + faces_bytes);
        const uint64_t loops_off = cursor; cursor = align_up_8(cursor + loops_bytes);
        const uint64_t coedges_off = cursor; cursor = align_up_8(cursor + coedges_bytes);
        const uint64_t edges_off = cursor; cursor = align_up_8(cursor + edges_bytes);
        const uint64_t ctrls_off = cursor; cursor = align_up_8(cursor + ctrls_bytes);
        const uint64_t knots_off = cursor; cursor = align_up_8(cursor + knots_bytes);
        const uint64_t mverts_off = cursor; cursor = align_up_8(cursor + mverts_bytes);
        const uint64_t midxs_off = cursor; cursor = align_up_8(cursor + midxs_bytes);
        const uint64_t strs_off = cursor; cursor = align_up_8(cursor + strs_bytes);

        std::vector<uint8_t> out(static_cast<size_t>(cursor), 0);

        BRP0_Header hdr{};
        hdr.magic = BRP0_MAGIC;
        hdr.version = BRP0_VERSION;
        hdr.total_bytes = cursor;
        hdr.components_offset = comps_off;
        hdr.nodes_offset = nodes_off;
        hdr.bodies_offset = bodies_off;
        hdr.faces_offset = faces_off;
        hdr.loops_offset = loops_off;
        hdr.coedges_offset = coedges_off;
        hdr.edges_offset = edges_off;
        hdr.nurbs_ctrl_offset = ctrls_off;
        hdr.nurbs_knot_offset = knots_off;
        hdr.mesh_verts_offset = mverts_off;
        hdr.mesh_idxs_offset = midxs_off;
        hdr.strings_offset = strs_off;
        hdr.flags = 0;
        hdr.component_count = static_cast<uint32_t>(components.size());
        hdr.node_count = static_cast<uint32_t>(nodes.size());
        hdr.body_count = static_cast<uint32_t>(bodies.size());
        hdr.face_count = static_cast<uint32_t>(faces.size());
        hdr.loop_count = static_cast<uint32_t>(loops.size());
        hdr.coedge_count = static_cast<uint32_t>(coedges.size());
        hdr.edge_count = static_cast<uint32_t>(edges.size());
        hdr.nurbs_ctrl_count = static_cast<uint32_t>(nurbs_ctrls.size());
        hdr.nurbs_knot_count = static_cast<uint32_t>(nurbs_knots.size());
        hdr.mesh_vert_count = static_cast<uint32_t>(mesh_verts.size());
        hdr.mesh_index_count = static_cast<uint32_t>(mesh_indices.size());
        hdr.strings_bytes = static_cast<uint32_t>(strings.size());

        std::memcpy(out.data(), &hdr, sizeof(hdr));
        if (comps_bytes) std::memcpy(out.data() + comps_off, components.data(), static_cast<size_t>(comps_bytes));
        if (nodes_bytes) std::memcpy(out.data() + nodes_off, nodes.data(), static_cast<size_t>(nodes_bytes));
        if (bodies_bytes) std::memcpy(out.data() + bodies_off, bodies.data(), static_cast<size_t>(bodies_bytes));
        if (faces_bytes) std::memcpy(out.data() + faces_off, faces.data(), static_cast<size_t>(faces_bytes));
        if (loops_bytes) std::memcpy(out.data() + loops_off, loops.data(), static_cast<size_t>(loops_bytes));
        if (coedges_bytes) std::memcpy(out.data() + coedges_off, coedges.data(), static_cast<size_t>(coedges_bytes));
        if (edges_bytes) std::memcpy(out.data() + edges_off, edges.data(), static_cast<size_t>(edges_bytes));
        if (ctrls_bytes) std::memcpy(out.data() + ctrls_off, nurbs_ctrls.data(), static_cast<size_t>(ctrls_bytes));
        if (knots_bytes) std::memcpy(out.data() + knots_off, nurbs_knots.data(), static_cast<size_t>(knots_bytes));
        if (mverts_bytes) std::memcpy(out.data() + mverts_off, mesh_verts.data(), static_cast<size_t>(mverts_bytes));
        if (midxs_bytes) std::memcpy(out.data() + midxs_off, mesh_indices.data(), static_cast<size_t>(midxs_bytes));
        if (strs_bytes) std::memcpy(out.data() + strs_off, strings.data(), static_cast<size_t>(strs_bytes));

        return out;
    }
};

struct RigidTransform {
    double origin_mm[3]{0.0, 0.0, 0.0};
    double x_axis[3]{1.0, 0.0, 0.0};
    double y_axis[3]{0.0, 1.0, 0.0};
    double z_axis[3]{0.0, 0.0, 1.0};
    float origin_f[3]{0.0f, 0.0f, 0.0f};
    float x_f[3]{1.0f, 0.0f, 0.0f};
    float y_f[3]{0.0f, 1.0f, 0.0f};
    float z_f[3]{0.0f, 0.0f, 1.0f};
    bool is_identity = true;
    bool is_rigid = true;
    bool is_rigid_positive = true;
    bool is_mirrored = false;

    static RigidTransform identity() {
        return RigidTransform{};
    }

    static RigidTransform from_cm_axes(
        const double origin_cm[3],
        const double x[3],
        const double y[3],
        const double z[3]
    ) {
        RigidTransform xf;
        xf.origin_mm[0] = origin_cm[0] * CM_TO_MM;
        xf.origin_mm[1] = origin_cm[1] * CM_TO_MM;
        xf.origin_mm[2] = origin_cm[2] * CM_TO_MM;
        std::memcpy(xf.x_axis, x, sizeof(xf.x_axis));
        std::memcpy(xf.y_axis, y, sizeof(xf.y_axis));
        std::memcpy(xf.z_axis, z, sizeof(xf.z_axis));
        xf.recompute_flags();
        return xf;
    }

    static RigidTransform from_matrix4x4_cm(const double m[16], bool row_major) {
        double orig_cm[3];
        double x[3], y[3], z[3];
        double b0, b1, b2, b3;
        if (row_major) {
            x[0] = m[0]; y[0] = m[1]; z[0] = m[2];  orig_cm[0] = m[3];
            x[1] = m[4]; y[1] = m[5]; z[1] = m[6];  orig_cm[1] = m[7];
            x[2] = m[8]; y[2] = m[9]; z[2] = m[10]; orig_cm[2] = m[11];
            b0 = m[12];  b1 = m[13];  b2 = m[14];   b3 = m[15];
        } else {
            x[0] = m[0];  x[1] = m[1];  x[2] = m[2];  b0 = m[3];
            y[0] = m[4];  y[1] = m[5];  y[2] = m[6];  b1 = m[7];
            z[0] = m[8];  z[1] = m[9];  z[2] = m[10]; b2 = m[11];
            orig_cm[0] = m[12]; orig_cm[1] = m[13]; orig_cm[2] = m[14]; b3 = m[15];
        }
        RigidTransform xf = from_cm_axes(orig_cm, x, y, z);
        if (std::fabs(b0) > 1e-6 || std::fabs(b1) > 1e-6 || std::fabs(b2) > 1e-6 || std::fabs(b3 - 1.0) > 1e-6) {
            xf.is_rigid = false;
            xf.is_rigid_positive = false;
            xf.is_mirrored = false;
            xf.is_identity = false;
        }
        return xf;
    }

    void recompute_flags() {
        auto len = [](const double v[3]) {
            return std::sqrt(v[0] * v[0] + v[1] * v[1] + v[2] * v[2]);
        };
        auto dot = [](const double a[3], const double b[3]) {
            return a[0] * b[0] + a[1] * b[1] + a[2] * b[2];
        };
        const double lx = len(x_axis);
        const double ly = len(y_axis);
        const double lz = len(z_axis);
        const double cx[3] = {
            y_axis[1] * z_axis[2] - y_axis[2] * z_axis[1],
            y_axis[2] * z_axis[0] - y_axis[0] * z_axis[2],
            y_axis[0] * z_axis[1] - y_axis[1] * z_axis[0],
        };
        const double det = dot(x_axis, cx);
        const bool orthonormal =
            std::fabs(lx - 1.0) < 1e-4 &&
            std::fabs(ly - 1.0) < 1e-4 &&
            std::fabs(lz - 1.0) < 1e-4 &&
            std::fabs(dot(x_axis, y_axis)) < 1e-4 &&
            std::fabs(dot(y_axis, z_axis)) < 1e-4 &&
            std::fabs(dot(z_axis, x_axis)) < 1e-4;

        is_rigid_positive = orthonormal && (det > 0.999);
        is_mirrored = orthonormal && (det < -0.999);
        is_rigid = is_rigid_positive || is_mirrored;

        is_identity = is_rigid_positive &&
            std::fabs(origin_mm[0]) < 1e-9 &&
            std::fabs(origin_mm[1]) < 1e-9 &&
            std::fabs(origin_mm[2]) < 1e-9 &&
            std::fabs(x_axis[0] - 1.0) < 1e-9 && std::fabs(x_axis[1]) < 1e-9 && std::fabs(x_axis[2]) < 1e-9 &&
            std::fabs(y_axis[0]) < 1e-9 && std::fabs(y_axis[1] - 1.0) < 1e-9 && std::fabs(y_axis[2]) < 1e-9 &&
            std::fabs(z_axis[0]) < 1e-9 && std::fabs(z_axis[1]) < 1e-9 && std::fabs(z_axis[2] - 1.0) < 1e-9;

        for (int i = 0; i < 3; ++i) {
            origin_f[i] = static_cast<float>(origin_mm[i]);
            x_f[i] = static_cast<float>(x_axis[i]);
            y_f[i] = static_cast<float>(y_axis[i]);
            z_f[i] = static_cast<float>(z_axis[i]);
        }
    }

    void transform_point(const double in_p[3], double out_p[3]) const {
        const double px = in_p[0], py = in_p[1], pz = in_p[2];
        out_p[0] = origin_mm[0] + x_axis[0] * px + y_axis[0] * py + z_axis[0] * pz;
        out_p[1] = origin_mm[1] + x_axis[1] * px + y_axis[1] * py + z_axis[1] * pz;
        out_p[2] = origin_mm[2] + x_axis[2] * px + y_axis[2] * py + z_axis[2] * pz;
    }

    void transform_vec(const double in_v[3], double out_v[3]) const {
        const double vx = in_v[0], vy = in_v[1], vz = in_v[2];
        out_v[0] = x_axis[0] * vx + y_axis[0] * vy + z_axis[0] * vz;
        out_v[1] = x_axis[1] * vx + y_axis[1] * vy + z_axis[1] * vz;
        out_v[2] = x_axis[2] * vx + y_axis[2] * vy + z_axis[2] * vz;
    }

    void transform_point_f32(const float in_p[3], float out_p[3]) const {
        const float px = in_p[0], py = in_p[1], pz = in_p[2];
        out_p[0] = origin_f[0] + x_f[0] * px + y_f[0] * py + z_f[0] * pz;
        out_p[1] = origin_f[1] + x_f[1] * px + y_f[1] * py + z_f[1] * pz;
        out_p[2] = origin_f[2] + x_f[2] * px + y_f[2] * py + z_f[2] * pz;
    }

    void transform_vec_f32(const float in_v[3], float out_v[3]) const {
        const float vx = in_v[0], vy = in_v[1], vz = in_v[2];
        out_v[0] = x_f[0] * vx + y_f[0] * vy + z_f[0] * vz;
        out_v[1] = x_f[1] * vx + y_f[1] * vy + z_f[1] * vz;
        out_v[2] = x_f[2] * vx + y_f[2] * vy + z_f[2] * vz;
    }
};

struct CachedBodyData {
    std::vector<BRP0_Face> faces;
    std::vector<BRP0_Loop> loops;
    std::vector<BRP0_CoEdge> coedges;
    std::vector<BRP0_Edge> edges;
    std::vector<BRP0_Nurbs_Ctrl> nurbs_ctrls;
    std::vector<double> nurbs_knots;
    std::vector<BRP0_Mesh_Vertex> mesh_verts;
    std::vector<uint32_t> mesh_indices;
    double bbox_min[3]{0.0, 0.0, 0.0};
    double bbox_max[3]{0.0, 0.0, 0.0};
    std::string body_name;
    std::string revision_id;
    bool valid = false;
};

struct CachedComponentData {
    std::string comp_revision_id;
    bool is_sheet_metal = false;
    std::string display_rev_id;
    std::string flat_rev_id;
    std::vector<std::string> score_rev_ids;
    CachedBodyData display_body;
    CachedBodyData flat_body;
    std::vector<CachedBodyData> score_bodies;
};

// --- Geometry Area Helpers (Eliminate Fusion ASM face->area() Calls) ---

inline double compute_mesh_area_mm2(
    const BRP0_Mesh_Vertex* verts,
    size_t vert_count,
    const uint32_t* indices,
    size_t index_count
) {
    double area2 = 0.0;
    for (size_t i = 0; i + 2 < index_count; i += 3) {
        const uint32_t i0 = indices[i + 0];
        const uint32_t i1 = indices[i + 1];
        const uint32_t i2 = indices[i + 2];
        if (i0 >= vert_count || i1 >= vert_count || i2 >= vert_count) continue;
        const float* a = verts[i0].pos;
        const float* b = verts[i1].pos;
        const float* c = verts[i2].pos;
        const double abx = static_cast<double>(b[0]) - static_cast<double>(a[0]);
        const double aby = static_cast<double>(b[1]) - static_cast<double>(a[1]);
        const double abz = static_cast<double>(b[2]) - static_cast<double>(a[2]);
        const double acx = static_cast<double>(c[0]) - static_cast<double>(a[0]);
        const double acy = static_cast<double>(c[1]) - static_cast<double>(a[1]);
        const double acz = static_cast<double>(c[2]) - static_cast<double>(a[2]);
        const double cx = aby * acz - abz * acy;
        const double cy = abz * acx - abx * acz;
        const double cz = abx * acy - aby * acx;
        area2 += std::sqrt(cx * cx + cy * cy + cz * cz);
    }
    return 0.5 * area2;
}

inline void eval_nurbs_point_3d(
    const CachedBodyData& body,
    const BRP0_Edge& edge,
    double t,
    double out_pt[3]
) {
    out_pt[0] = out_pt[1] = out_pt[2] = 0.0;
    const uint32_t n = edge.nurbs_ctrl_count;
    const uint32_t p = edge.nurbs_degree;
    const uint32_t kcnt = edge.nurbs_knot_count;
    if (n == 0 || edge.nurbs_ctrl_start + n > body.nurbs_ctrls.size()) return;
    if (kcnt < n + p + 1 || edge.nurbs_knot_start + kcnt > body.nurbs_knots.size()) {
        const size_t idx = (t <= 0.5) ? 0 : (n - 1);
        std::memcpy(out_pt, body.nurbs_ctrls[edge.nurbs_ctrl_start + idx].pos, 3 * sizeof(double));
        return;
    }
    const double* knots = body.nurbs_knots.data() + edge.nurbs_knot_start;
    const BRP0_Nurbs_Ctrl* ctrls = body.nurbs_ctrls.data() + edge.nurbs_ctrl_start;
    const double u_min = knots[p];
    const double u_max = knots[n];
    const double u = u_min + (u_max - u_min) * std::clamp(t, 0.0, 1.0);

    // Find knot span
    uint32_t span = p;
    if (u >= u_max) {
        span = n - 1;
    } else {
        uint32_t lo = p, hi = n;
        span = (lo + hi) / 2;
        while (u < knots[span] || u >= knots[span + 1]) {
            if (u < knots[span]) hi = span;
            else lo = span;
            span = (lo + hi) / 2;
            if (hi <= lo + 1) {
                span = lo;
                break;
            }
        }
    }

    // De Boor in homogeneous coordinates (supports degree <= 15 on stack)
    const uint32_t deg = std::min<uint32_t>(p, 15u);
    double d[16][4];
    for (uint32_t j = 0; j <= deg; ++j) {
        const uint32_t ci = (span >= deg) ? (span - deg + j) : j;
        const BRP0_Nurbs_Ctrl& c = ctrls[std::min<uint32_t>(ci, n - 1)];
        const double w = (c.weight > 0.0) ? c.weight : 1.0;
        d[j][0] = c.pos[0] * w;
        d[j][1] = c.pos[1] * w;
        d[j][2] = c.pos[2] * w;
        d[j][3] = w;
    }
    for (uint32_t r = 1; r <= deg; ++r) {
        for (uint32_t j = deg; j >= r; --j) {
            const double left = knots[span - deg + j];
            const double right = knots[span + 1 + j - r];
            const double denom = right - left;
            const double alpha = (std::fabs(denom) > 1e-14) ? ((u - left) / denom) : 0.0;
            for (int k = 0; k < 4; ++k) {
                d[j][k] = (1.0 - alpha) * d[j - 1][k] + alpha * d[j][k];
            }
        }
    }
    const double inv_w = (std::fabs(d[deg][3]) > 1e-14) ? (1.0 / d[deg][3]) : 1.0;
    out_pt[0] = d[deg][0] * inv_w;
    out_pt[1] = d[deg][1] * inv_w;
    out_pt[2] = d[deg][2] * inv_w;
}

inline double compute_planar_face_area_mm2(
    const CachedBodyData& body,
    const BRP0_Face& f,
    uint32_t loop_start,
    uint32_t loop_count
) {
    constexpr double PI_VAL = 3.14159265358979323846;
    auto dot3 = [](const double a[3], const double b[3]) {
        return a[0] * b[0] + a[1] * b[1] + a[2] * b[2];
    };
    auto cross3 = [](const double a[3], const double b[3], double out[3]) {
        out[0] = a[1] * b[2] - a[2] * b[1];
        out[1] = a[2] * b[0] - a[0] * b[2];
        out[2] = a[0] * b[1] - a[1] * b[0];
    };
    auto norm3 = [](double v[3]) -> bool {
        const double l = std::sqrt(v[0] * v[0] + v[1] * v[1] + v[2] * v[2]);
        if (l <= 1e-12) return false;
        const double inv = 1.0 / l;
        v[0] *= inv; v[1] *= inv; v[2] *= inv;
        return true;
    };

    double n[3] = {f.normal[0], f.normal[1], f.normal[2]};
    if (!norm3(n)) return 0.0;
    const double un = dot3(f.u_axis, n);
    double u[3] = {f.u_axis[0] - n[0] * un, f.u_axis[1] - n[1] * un, f.u_axis[2] - n[2] * un};
    if (!norm3(u)) {
        const double fb[3] = {(std::fabs(n[0]) > 0.9) ? 0.0 : 1.0, (std::fabs(n[0]) > 0.9) ? 1.0 : 0.0, 0.0};
        const double fn = dot3(fb, n);
        u[0] = fb[0] - n[0] * fn;
        u[1] = fb[1] - n[1] * fn;
        u[2] = fb[2] - n[2] * fn;
        if (!norm3(u)) return 0.0;
    }
    double v[3];
    cross3(n, u, v);

    auto proj2 = [&](const double p[3], double& ox, double& oy) {
        const double dx = p[0] - f.origin[0];
        const double dy = p[1] - f.origin[1];
        const double dz = p[2] - f.origin[2];
        ox = dx * u[0] + dy * u[1] + dz * u[2];
        oy = dx * v[0] + dy * v[1] + dz * v[2];
    };

    double signed_area = 0.0;
    const uint32_t loop_end = std::min<uint32_t>(loop_start + loop_count, static_cast<uint32_t>(body.loops.size()));
    for (uint32_t li = loop_start; li < loop_end; ++li) {
        const BRP0_Loop& lp = body.loops[li];
        const uint32_t ce_end = std::min<uint32_t>(lp.coedge_start + lp.coedge_count, static_cast<uint32_t>(body.coedges.size()));
        for (uint32_t ci = lp.coedge_start; ci < ce_end; ++ci) {
            const BRP0_CoEdge& ce = body.coedges[ci];
            if (ce.edge_id >= body.edges.size()) continue;
            const BRP0_Edge& e = body.edges[ce.edge_id];
            const bool opposed = (ce.is_opposed_to_edge != 0);

            switch (e.curve_type) {
            case CURVE_LINE: {
                double x0, y0, x1, y1;
                proj2(opposed ? e.p1 : e.p0, x0, y0);
                proj2(opposed ? e.p0 : e.p1, x1, y1);
                signed_area += 0.5 * (x0 * y1 - x1 * y0);
                break;
            }
            case CURVE_ARC: {
                double an[3] = {e.p1[0], e.p1[1], e.p1[2]};
                if (!norm3(an)) break;
                const double rn = dot3(e.p2, an);
                double au[3] = {e.p2[0] - an[0] * rn, e.p2[1] - an[1] * rn, e.p2[2] - an[2] * rn};
                if (!norm3(au)) break;
                double av[3];
                cross3(an, au, av);
                const double a0 = opposed ? e.end_angle : e.start_angle;
                const double a1 = opposed ? e.start_angle : e.end_angle;
                const double c0 = std::cos(a0), s0 = std::sin(a0);
                const double c1 = std::cos(a1), s1 = std::sin(a1);
                const double sp[3] = {
                    e.p0[0] + e.radius * (au[0] * c0 + av[0] * s0),
                    e.p0[1] + e.radius * (au[1] * c0 + av[1] * s0),
                    e.p0[2] + e.radius * (au[2] * c0 + av[2] * s0),
                };
                const double ep[3] = {
                    e.p0[0] + e.radius * (au[0] * c1 + av[0] * s1),
                    e.p0[1] + e.radius * (au[1] * c1 + av[1] * s1),
                    e.p0[2] + e.radius * (au[2] * c1 + av[2] * s1),
                };
                double x0, y0, x1, y1;
                proj2(sp, x0, y0);
                proj2(ep, x1, y1);
                signed_area += 0.5 * (x0 * y1 - x1 * y0);
                const double delta = std::clamp(std::fabs(e.end_angle - e.start_angle), 0.0, 2.0 * PI_VAL);
                const bool same_n = dot3(an, n) >= 0.0;
                const bool is_ccw = (same_n != opposed);
                const double seg = 0.5 * e.radius * e.radius * (delta - std::sin(delta));
                signed_area += is_ccw ? seg : -seg;
                break;
            }
            case CURVE_CIRCLE: {
                double cn[3] = {e.p1[0], e.p1[1], e.p1[2]};
                if (!norm3(cn)) break;
                const bool same_n = dot3(cn, n) >= 0.0;
                const bool is_ccw = (same_n != opposed);
                const double circ_a = PI_VAL * e.radius * e.radius;
                signed_area += is_ccw ? circ_a : -circ_a;
                break;
            }
            case CURVE_ELLIPSE: {
                double en[3] = {e.p1[0], e.p1[1], e.p1[2]};
                if (!norm3(en)) break;
                const bool same_n = dot3(en, n) >= 0.0;
                const bool is_ccw = (same_n != opposed);
                const double ell_a = PI_VAL * e.radius * e.minor_radius;
                signed_area += is_ccw ? ell_a : -ell_a;
                break;
            }
            case CURVE_NURBS: {
                constexpr int N_SAMPLES = 24;
                double prev3[3];
                eval_nurbs_point_3d(body, e, opposed ? 1.0 : 0.0, prev3);
                double x0, y0;
                proj2(prev3, x0, y0);
                for (int s = 1; s <= N_SAMPLES; ++s) {
                    const double frac = static_cast<double>(s) / static_cast<double>(N_SAMPLES);
                    const double t = opposed ? (1.0 - frac) : frac;
                    double cur3[3];
                    eval_nurbs_point_3d(body, e, t, cur3);
                    double x1, y1;
                    proj2(cur3, x1, y1);
                    signed_area += 0.5 * (x0 * y1 - x1 * y0);
                    x0 = x1;
                    y0 = y1;
                }
                break;
            }
            default:
                break;
            }
        }
    }
    return std::fabs(signed_area);
}

// --- Planar Face Triangulation (Replaces Fusion displayMeshes() For Planar Faces) ---
//
// Fusion's per-face displayMeshes() costs several ms per face. Planar faces are triangulated
// locally from their exact loops instead: sample each co-edge into a 2D polyline in the face's
// right-handed basis, bridge holes into the outer loop, then ear-clip. Any failure leaves the
// body untouched so the caller can fall back to Fusion's mesh.

constexpr double PLANAR_MESH_CHORD_TOL_MM = 0.05;
constexpr uint32_t PLANAR_MESH_MAX_CURVE_SEGS = 256;

inline bool planar_norm3(double a[3]) {
    const double l = std::sqrt(a[0] * a[0] + a[1] * a[1] + a[2] * a[2]);
    if (l <= 1e-12) return false;
    const double inv = 1.0 / l;
    a[0] *= inv;
    a[1] *= inv;
    a[2] *= inv;
    return true;
}

// Right-handed in-plane basis: n = face normal, u = u_axis made perpendicular to n, v = cross(n, u).
inline bool planar_face_frame(const BRP0_Face& f, double n[3], double u[3], double v[3]) {
    n[0] = f.normal[0]; n[1] = f.normal[1]; n[2] = f.normal[2];
    if (!planar_norm3(n)) return false;
    const double un = f.u_axis[0] * n[0] + f.u_axis[1] * n[1] + f.u_axis[2] * n[2];
    u[0] = f.u_axis[0] - n[0] * un;
    u[1] = f.u_axis[1] - n[1] * un;
    u[2] = f.u_axis[2] - n[2] * un;
    if (!planar_norm3(u)) {
        const double fb[3] = {(std::fabs(n[0]) > 0.9) ? 0.0 : 1.0, (std::fabs(n[0]) > 0.9) ? 1.0 : 0.0, 0.0};
        const double fn = fb[0] * n[0] + fb[1] * n[1] + fb[2] * n[2];
        u[0] = fb[0] - n[0] * fn;
        u[1] = fb[1] - n[1] * fn;
        u[2] = fb[2] - n[2] * fn;
        if (!planar_norm3(u)) return false;
    }
    v[0] = n[1] * u[2] - n[2] * u[1];
    v[1] = n[2] * u[0] - n[0] * u[2];
    v[2] = n[0] * u[1] - n[1] * u[0];
    return true;
}

inline uint32_t planar_curve_segments(double radius, double sweep) {
    constexpr double TWO_PI = 6.28318530717958647692;
    sweep = std::fabs(sweep);
    double segs = std::max(1.0, std::ceil(8.0 * sweep / TWO_PI));
    if (radius > PLANAR_MESH_CHORD_TOL_MM) {
        const double step = 2.0 * std::acos(1.0 - PLANAR_MESH_CHORD_TOL_MM / radius);
        if (step > 1e-9) segs = std::max(segs, std::ceil(sweep / step));
    }
    return static_cast<uint32_t>(std::min<double>(segs, PLANAR_MESH_MAX_CURVE_SEGS));
}

// Appends 3D points from the co-edge's start up to (excluding) its end, in co-edge direction.
inline bool append_coedge_points_3d(
    const CachedBodyData& body,
    const BRP0_Edge& e,
    bool opposed,
    std::vector<double>& out_xyz
) {
    constexpr double TWO_PI = 6.28318530717958647692;
    auto push = [&](double x, double y, double z) {
        out_xyz.push_back(x);
        out_xyz.push_back(y);
        out_xyz.push_back(z);
    };

    switch (e.curve_type) {
    case CURVE_LINE: {
        const double* s = opposed ? e.p1 : e.p0;
        push(s[0], s[1], s[2]);
        return true;
    }
    case CURVE_ARC:
    case CURVE_CIRCLE:
    case CURVE_ELLIPSE: {
        // an = curve normal, au = reference (zero-angle) axis, av = cross(an, au); angles run CCW about an
        double an[3] = {e.p1[0], e.p1[1], e.p1[2]};
        if (!planar_norm3(an)) return false;
        double r[3];
        if (e.curve_type == CURVE_CIRCLE) {
            r[0] = (std::fabs(an[0]) > 0.9) ? 0.0 : 1.0;
            r[1] = (std::fabs(an[0]) > 0.9) ? 1.0 : 0.0;
            r[2] = 0.0;
        } else {
            r[0] = e.p2[0]; r[1] = e.p2[1]; r[2] = e.p2[2];
        }
        const double rn = r[0] * an[0] + r[1] * an[1] + r[2] * an[2];
        double au[3] = {r[0] - an[0] * rn, r[1] - an[1] * rn, r[2] - an[2] * rn};
        if (!planar_norm3(au)) return false;
        const double av[3] = {
            an[1] * au[2] - an[2] * au[1],
            an[2] * au[0] - an[0] * au[2],
            an[0] * au[1] - an[1] * au[0],
        };
        const double ra = e.radius;
        const double rb = (e.curve_type == CURVE_ELLIPSE) ? e.minor_radius : e.radius;
        if (ra <= 1e-9 || rb <= 1e-9) return false;
        const double a0 = (e.curve_type == CURVE_ARC) ? e.start_angle : 0.0;
        const double a1 = (e.curve_type == CURVE_ARC) ? e.end_angle : TWO_PI;
        const uint32_t segs = std::max<uint32_t>(
            planar_curve_segments(std::min(ra, rb), a1 - a0),
            (e.curve_type == CURVE_ARC) ? 1u : 3u
        );
        for (uint32_t s = 0; s < segs; ++s) {
            const double frac = static_cast<double>(s) / static_cast<double>(segs);
            const double t = opposed ? (a1 - (a1 - a0) * frac) : (a0 + (a1 - a0) * frac);
            const double ct = std::cos(t), st = std::sin(t);
            push(e.p0[0] + ra * ct * au[0] + rb * st * av[0],
                 e.p0[1] + ra * ct * au[1] + rb * st * av[1],
                 e.p0[2] + ra * ct * au[2] + rb * st * av[2]);
        }
        return true;
    }
    case CURVE_NURBS: {
        const uint32_t n = e.nurbs_ctrl_count;
        const uint32_t p = e.nurbs_degree;
        if (n < 2 || e.nurbs_ctrl_start + n > body.nurbs_ctrls.size()) return false;
        // Sample breakpoints at every distinct knot so degree-1 corners are kept exactly
        std::vector<double> breaks;
        const uint32_t kcnt = e.nurbs_knot_count;
        if (kcnt >= n + p + 1 && e.nurbs_knot_start + kcnt <= body.nurbs_knots.size()) {
            const double* k = body.nurbs_knots.data() + e.nurbs_knot_start;
            const double k0 = k[p], k1 = k[n];
            if (!(k1 > k0)) return false;
            for (uint32_t i = p; i <= n; ++i) {
                const double t = (k[i] - k0) / (k1 - k0);
                if (breaks.empty() || t > breaks.back() + 1e-12) breaks.push_back(t);
            }
        }
        if (breaks.size() < 2) breaks = {0.0, 1.0};
        double poly_len = 0.0;
        const BRP0_Nurbs_Ctrl* cp = body.nurbs_ctrls.data() + e.nurbs_ctrl_start;
        for (uint32_t i = 1; i < n; ++i) {
            const double dx = cp[i].pos[0] - cp[i - 1].pos[0];
            const double dy = cp[i].pos[1] - cp[i - 1].pos[1];
            const double dz = cp[i].pos[2] - cp[i - 1].pos[2];
            poly_len += std::sqrt(dx * dx + dy * dy + dz * dz);
        }
        const size_t spans = breaks.size() - 1;
        const double total = (p <= 1)
            ? static_cast<double>(spans)
            : std::clamp<double>(std::ceil(poly_len / 0.5), 16.0, static_cast<double>(PLANAR_MESH_MAX_CURVE_SEGS));
        const size_t per_span = std::max<size_t>(1, static_cast<size_t>(std::ceil(total / static_cast<double>(spans))));
        for (size_t si = 0; si < spans; ++si) {
            for (size_t k = 0; k < per_span; ++k) {
                const double ts = breaks[si] + (breaks[si + 1] - breaks[si]) * static_cast<double>(k) / static_cast<double>(per_span);
                double pt[3];
                eval_nurbs_point_3d(body, e, opposed ? (1.0 - ts) : ts, pt);
                push(pt[0], pt[1], pt[2]);
            }
        }
        return true;
    }
    default:
        return false;
    }
}

// Polygon-with-holes ear clipping, ported from mapbox/earcut (ISC License, Copyright (c) 2016 Mapbox):
// hole bridging with sector checks, degenerate point filtering, local intersection curing and
// polygon splitting as last resort. The z-order hash is omitted; faces are small enough.
struct EarNode {
    uint32_t i;   // index into the caller's point arrays
    double x, y;
    int prev, next;
    bool steiner;
};

struct EarcutState {
    std::vector<EarNode> nodes;
    std::vector<uint32_t>* tris = nullptr;
    size_t guard = 0; // bounds recursion work on pathological input

    EarNode& n(int k) { return nodes[static_cast<size_t>(k)]; }

    int insert_node(uint32_t i, double x, double y, int last) {
        const int k = static_cast<int>(nodes.size());
        nodes.push_back(EarNode{i, x, y, k, k, false});
        if (last >= 0) {
            n(k).next = n(last).next;
            n(k).prev = last;
            n(n(last).next).prev = k;
            n(last).next = k;
        }
        return k;
    }
    void remove_node(int p) {
        n(n(p).next).prev = n(p).prev;
        n(n(p).prev).next = n(p).next;
    }
    double area(int p, int q, int r) {
        return (n(q).y - n(p).y) * (n(r).x - n(q).x) - (n(q).x - n(p).x) * (n(r).y - n(q).y);
    }
    bool equals(int a, int b) { return n(a).x == n(b).x && n(a).y == n(b).y; }
    static int sign(double v) { return (v > 0.0) - (v < 0.0); }
    bool on_segment(int p, int q, int r) {
        return n(q).x <= std::max(n(p).x, n(r).x) && n(q).x >= std::min(n(p).x, n(r).x) &&
               n(q).y <= std::max(n(p).y, n(r).y) && n(q).y >= std::min(n(p).y, n(r).y);
    }
    bool intersects(int p1, int q1, int p2, int q2) {
        const int o1 = sign(area(p1, q1, p2));
        const int o2 = sign(area(p1, q1, q2));
        const int o3 = sign(area(p2, q2, p1));
        const int o4 = sign(area(p2, q2, q1));
        if (o1 != o2 && o3 != o4) return true;
        if (o1 == 0 && on_segment(p1, p2, q1)) return true;
        if (o2 == 0 && on_segment(p1, q2, q1)) return true;
        if (o3 == 0 && on_segment(p2, p1, q2)) return true;
        if (o4 == 0 && on_segment(p2, q1, q2)) return true;
        return false;
    }
    bool intersects_polygon(int a, int b) {
        int p = a;
        do {
            const int pn = n(p).next;
            if (n(p).i != n(a).i && n(pn).i != n(a).i && n(p).i != n(b).i && n(pn).i != n(b).i &&
                intersects(p, pn, a, b)) {
                return true;
            }
            p = pn;
        } while (p != a);
        return false;
    }
    bool locally_inside(int a, int b) {
        return area(n(a).prev, a, n(a).next) < 0.0
            ? (area(a, b, n(a).next) >= 0.0 && area(a, n(a).prev, b) >= 0.0)
            : (area(a, b, n(a).prev) < 0.0 || area(a, n(a).next, b) < 0.0);
    }
    bool middle_inside(int a, int b) {
        int p = a;
        bool inside = false;
        const double mx = (n(a).x + n(b).x) * 0.5, my = (n(a).y + n(b).y) * 0.5;
        do {
            const int pn = n(p).next;
            if (((n(p).y > my) != (n(pn).y > my)) && n(pn).y != n(p).y &&
                (mx < (n(pn).x - n(p).x) * (my - n(p).y) / (n(pn).y - n(p).y) + n(p).x)) {
                inside = !inside;
            }
            p = pn;
        } while (p != a);
        return inside;
    }
    static bool point_in_triangle(double ax, double ay, double bx, double by, double cx, double cy, double qx, double qy) {
        return (cx - qx) * (ay - qy) >= (ax - qx) * (cy - qy) &&
               (ax - qx) * (by - qy) >= (bx - qx) * (ay - qy) &&
               (bx - qx) * (cy - qy) >= (cx - qx) * (by - qy);
    }
    bool is_valid_diagonal(int a, int b) {
        return n(n(a).next).i != n(b).i && n(n(a).prev).i != n(b).i && !intersects_polygon(a, b) &&
               ((locally_inside(a, b) && locally_inside(b, a) && middle_inside(a, b) &&
                 (area(n(a).prev, a, n(b).prev) != 0.0 || area(a, n(b).prev, b) != 0.0)) ||
                (equals(a, b) && area(n(a).prev, a, n(a).next) > 0.0 && area(n(b).prev, b, n(b).next) > 0.0));
    }
    int split_polygon(int a, int b) {
        const int a2 = insert_node(n(a).i, n(a).x, n(a).y, -1);
        const int b2 = insert_node(n(b).i, n(b).x, n(b).y, -1);
        const int an = n(a).next, bp = n(b).prev;
        n(a).next = b;
        n(b).prev = a;
        n(a2).next = an;
        n(an).prev = a2;
        n(b2).next = a2;
        n(a2).prev = b2;
        n(bp).next = b2;
        n(b2).prev = bp;
        return b2;
    }
    int filter_points(int start, int end = -1) {
        if (start < 0) return start;
        if (end < 0) end = start;
        int p = start;
        bool again;
        do {
            again = false;
            if (!n(p).steiner && (equals(p, n(p).next) || area(n(p).prev, p, n(p).next) == 0.0)) {
                remove_node(p);
                p = end = n(p).prev;
                if (p == n(p).next) break;
                again = true;
            } else {
                p = n(p).next;
            }
        } while (again || p != end);
        return end;
    }
    int linked_list(const std::vector<double>& px, const std::vector<double>& py, const std::vector<uint32_t>& ring, bool clockwise) {
        double sum = 0.0;
        for (size_t i = 0, j = ring.size() - 1; i < ring.size(); j = i++) {
            sum += (px[ring[j]] - px[ring[i]]) * (py[ring[i]] + py[ring[j]]);
        }
        int last = -1;
        if (clockwise == (sum > 0.0)) {
            for (size_t i = 0; i < ring.size(); ++i) last = insert_node(ring[i], px[ring[i]], py[ring[i]], last);
        } else {
            for (size_t i = ring.size(); i-- > 0;) last = insert_node(ring[i], px[ring[i]], py[ring[i]], last);
        }
        if (last >= 0 && equals(last, n(last).next)) {
            remove_node(last);
            last = n(last).next;
        }
        return last;
    }
    bool sector_contains_sector(int m, int p) {
        return area(n(m).prev, m, n(p).prev) < 0.0 && area(n(p).next, m, n(m).next) < 0.0;
    }
    int find_hole_bridge(int hole, int outer) {
        int p = outer;
        const double hx = n(hole).x, hy = n(hole).y;
        double qx = -std::numeric_limits<double>::infinity();
        int m = -1;
        do {
            const int pn = n(p).next;
            if (hy <= n(p).y && hy >= n(pn).y && n(pn).y != n(p).y) {
                const double x = n(p).x + (hy - n(p).y) * (n(pn).x - n(p).x) / (n(pn).y - n(p).y);
                if (x <= hx && x > qx) {
                    qx = x;
                    m = (n(p).x < n(pn).x) ? p : pn;
                    if (x == hx) return m; // hole touches the outer segment
                }
            }
            p = pn;
        } while (p != outer);
        if (m < 0) return -1;
        const int stop = m;
        const double mx = n(m).x, my = n(m).y;
        double tan_min = std::numeric_limits<double>::infinity();
        p = m;
        do {
            if (hx >= n(p).x && n(p).x >= mx && hx != n(p).x &&
                point_in_triangle(hy < my ? hx : qx, hy, mx, my, hy < my ? qx : hx, hy, n(p).x, n(p).y)) {
                const double tn = std::fabs(hy - n(p).y) / (hx - n(p).x);
                if (locally_inside(p, hole) &&
                    (tn < tan_min || (tn == tan_min && (n(p).x > n(m).x || (n(p).x == n(m).x && sector_contains_sector(m, p)))))) {
                    m = p;
                    tan_min = tn;
                }
            }
            p = n(p).next;
        } while (p != stop);
        return m;
    }
    bool is_ear(int ear) {
        const int a = n(ear).prev, b = ear, c = n(ear).next;
        if (area(a, b, c) >= 0.0) return false; // reflex
        const double ax = n(a).x, bx = n(b).x, cx = n(c).x, ay = n(a).y, by = n(b).y, cy = n(c).y;
        const double x0 = std::min({ax, bx, cx}), y0 = std::min({ay, by, cy});
        const double x1 = std::max({ax, bx, cx}), y1 = std::max({ay, by, cy});
        int p = n(c).next;
        while (p != a) {
            if (n(p).x >= x0 && n(p).x <= x1 && n(p).y >= y0 && n(p).y <= y1 &&
                !(n(p).x == ax && n(p).y == ay) &&
                point_in_triangle(ax, ay, bx, by, cx, cy, n(p).x, n(p).y) &&
                area(n(p).prev, p, n(p).next) >= 0.0) {
                return false;
            }
            p = n(p).next;
        }
        return true;
    }
    void emit(int a, int b, int c) {
        tris->push_back(n(a).i);
        tris->push_back(n(b).i);
        tris->push_back(n(c).i);
    }
    int cure_local_intersections(int start) {
        int p = start;
        do {
            const int a = n(p).prev, b = n(n(p).next).next;
            if (!equals(a, b) && intersects(a, p, n(p).next, b) && locally_inside(a, b) && locally_inside(b, a)) {
                emit(a, p, b);
                remove_node(p);
                remove_node(n(p).next);
                p = start = b;
            }
            p = n(p).next;
        } while (p != start);
        return filter_points(p);
    }
    void split_earcut(int start) {
        int a = start;
        do {
            int b = n(n(a).next).next;
            while (b != n(a).prev) {
                if (n(a).i != n(b).i && is_valid_diagonal(a, b)) {
                    int c = split_polygon(a, b);
                    a = filter_points(a, n(a).next);
                    c = filter_points(c, n(c).next);
                    earcut_linked(a, 0);
                    earcut_linked(c, 0);
                    return;
                }
                b = n(b).next;
            }
            a = n(a).next;
        } while (a != start);
    }
    void earcut_linked(int ear, int pass) {
        if (ear < 0 || ++guard > 64) return;
        int stop = ear;
        while (n(ear).prev != n(ear).next) {
            const int prev = n(ear).prev, next = n(ear).next;
            if (is_ear(ear)) {
                emit(prev, ear, next);
                remove_node(ear);
                ear = n(next).next;
                stop = n(next).next;
                continue;
            }
            ear = next;
            if (ear == stop) {
                if (pass == 0) {
                    earcut_linked(filter_points(ear), 1);
                } else if (pass == 1) {
                    earcut_linked(cure_local_intersections(filter_points(ear)), 2);
                } else {
                    split_earcut(ear);
                }
                break;
            }
        }
    }
};

// rings[0] is the outer ring, the rest are holes; any winding. Emits indices into px/py.
inline bool earcut_rings(
    const std::vector<double>& px,
    const std::vector<double>& py,
    const std::vector<std::vector<uint32_t>>& rings,
    std::vector<uint32_t>& out_tris
) {
    EarcutState st;
    size_t total = 0;
    for (const auto& r : rings) total += r.size();
    st.nodes.reserve(total + 4 * rings.size() + 64);
    st.tris = &out_tris;
    out_tris.reserve(3 * (total + 2 * rings.size()));
    int outer = st.linked_list(px, py, rings[0], true);
    if (outer < 0 || st.n(outer).next == st.n(outer).prev) return false;
    if (rings.size() > 1) {
        std::vector<int> queue;
        queue.reserve(rings.size() - 1);
        for (size_t ri = 1; ri < rings.size(); ++ri) {
            const int list = st.linked_list(px, py, rings[ri], false);
            if (list < 0) return false;
            if (list == st.n(list).next) st.n(list).steiner = true;
            int p = list, leftmost = list;
            do {
                if (st.n(p).x < st.n(leftmost).x || (st.n(p).x == st.n(leftmost).x && st.n(p).y < st.n(leftmost).y)) leftmost = p;
                p = st.n(p).next;
            } while (p != list);
            queue.push_back(leftmost);
        }
        std::sort(queue.begin(), queue.end(), [&](int a, int b) { return st.n(a).x < st.n(b).x; });
        for (int hole : queue) {
            const int bridge = st.find_hole_bridge(hole, outer);
            if (bridge < 0) return false;
            const int bridge_rev = st.split_polygon(bridge, hole);
            st.filter_points(bridge_rev, st.n(bridge_rev).next);
            outer = st.filter_points(bridge, st.n(bridge).next);
        }
    }
    st.earcut_linked(outer, 0);
    return !out_tris.empty();
}

// Appends a triangle mesh for one planar face to body.mesh_verts / body.mesh_indices.
// Returns false (and appends nothing) when the loops cannot be triangulated cleanly.
inline bool triangulate_planar_face(
    CachedBodyData& body,
    const BRP0_Face& f,
    uint32_t face_id,
    uint32_t loop_start,
    uint32_t loop_count
) {
    double n[3], u[3], v[3];
    if (!planar_face_frame(f, n, u, v)) return false;
    const uint32_t loop_end = loop_start + loop_count;
    if (loop_count == 0 || loop_end > body.loops.size()) return false;

    std::vector<double> px, py;               // 2D points of every ring
    std::vector<std::vector<uint32_t>> rings; // rings[0] = outer after reordering
    std::vector<double> xyz;
    int outer_ring = -1;
    for (uint32_t li = loop_start; li < loop_end; ++li) {
        const BRP0_Loop& lp = body.loops[li];
        if (static_cast<size_t>(lp.coedge_start) + lp.coedge_count > body.coedges.size()) return false;
        xyz.clear();
        for (uint32_t ci = lp.coedge_start; ci < lp.coedge_start + lp.coedge_count; ++ci) {
            const BRP0_CoEdge& ce = body.coedges[ci];
            if (ce.edge_id >= body.edges.size()) return false;
            if (!append_coedge_points_3d(body, body.edges[ce.edge_id], ce.is_opposed_to_edge != 0, xyz)) return false;
        }
        std::vector<uint32_t> ring;
        for (size_t i = 0; i + 2 < xyz.size(); i += 3) {
            const double dx = xyz[i + 0] - f.origin[0];
            const double dy = xyz[i + 1] - f.origin[1];
            const double dz = xyz[i + 2] - f.origin[2];
            const double x = dx * u[0] + dy * u[1] + dz * u[2];
            const double y = dx * v[0] + dy * v[1] + dz * v[2];
            if (!ring.empty() && std::fabs(px[ring.back()] - x) < 1e-7 && std::fabs(py[ring.back()] - y) < 1e-7) continue;
            ring.push_back(static_cast<uint32_t>(px.size()));
            px.push_back(x);
            py.push_back(y);
        }
        while (ring.size() > 1 &&
               std::fabs(px[ring.front()] - px[ring.back()]) < 1e-7 &&
               std::fabs(py[ring.front()] - py[ring.back()]) < 1e-7) {
            ring.pop_back();
        }
        if (ring.size() < 3) return false;
        if (lp.is_outer) {
            if (outer_ring >= 0) return false;
            outer_ring = static_cast<int>(rings.size());
        }
        rings.push_back(std::move(ring));
    }
    if (outer_ring < 0) return false;
    if (outer_ring != 0) std::swap(rings[0], rings[static_cast<size_t>(outer_ring)]);

    auto cross = [&](uint32_t a, uint32_t b, uint32_t c) {
        return (px[b] - px[a]) * (py[c] - py[a]) - (py[b] - py[a]) * (px[c] - px[a]);
    };

    // Outer ring CCW, holes CW; net polygon area for validation
    double poly_area = 0.0;
    for (size_t ri = 0; ri < rings.size(); ++ri) {
        std::vector<uint32_t>& r = rings[ri];
        double a = 0.0;
        for (size_t i = 0, j = r.size() - 1; i < r.size(); j = i++) {
            a += px[r[j]] * py[r[i]] - px[r[i]] * py[r[j]];
        }
        a *= 0.5;
        if ((a > 0.0) != (ri == 0)) {
            std::reverse(r.begin(), r.end());
            a = -a;
        }
        poly_area += a;
    }
    if (!(poly_area > 1e-9)) return false;

    // Triangulate the outer ring with its holes (earcut port below)
    std::vector<uint32_t> tris;
    if (!earcut_rings(px, py, rings, tris)) return false;

    // Make every triangle CCW about the face normal, then require exact coverage of the polygon area:
    // overlapping or missing triangles change the sum, so any bad triangulation falls back to Fusion.
    double tri_area = 0.0;
    for (size_t t = 0; t + 2 < tris.size(); t += 3) {
        double a2 = cross(tris[t], tris[t + 1], tris[t + 2]);
        if (a2 < 0.0) {
            std::swap(tris[t + 1], tris[t + 2]);
            a2 = -a2;
        }
        tri_area += 0.5 * a2;
    }
    if (tris.empty() || std::fabs(tri_area - poly_area) > 1e-6 * std::max(1.0, poly_area)) return false;

    const uint32_t base = static_cast<uint32_t>(body.mesh_verts.size());
    body.mesh_verts.reserve(body.mesh_verts.size() + px.size());
    for (size_t i = 0; i < px.size(); ++i) {
        BRP0_Mesh_Vertex mv{};
        mv.pos[0] = static_cast<float>(f.origin[0] + px[i] * u[0] + py[i] * v[0]);
        mv.pos[1] = static_cast<float>(f.origin[1] + px[i] * u[1] + py[i] * v[1]);
        mv.pos[2] = static_cast<float>(f.origin[2] + px[i] * u[2] + py[i] * v[2]);
        mv.normal[0] = static_cast<float>(n[0]);
        mv.normal[1] = static_cast<float>(n[1]);
        mv.normal[2] = static_cast<float>(n[2]);
        mv.face_id = face_id;
        mv.body_id = 0;
        body.mesh_verts.push_back(mv);
    }
    body.mesh_indices.reserve(body.mesh_indices.size() + tris.size());
    for (uint32_t idx : tris) body.mesh_indices.push_back(base + idx);
    return true;
}

// --- Core Disjoint-Slice Transform Kernel (Supports Proper + Mirrored Rigid Transforms) ---

struct BodySliceTarget {
    uint32_t body_id = 0;
    uint32_t comp_idx = U32_MAX_VAL;
    uint32_t node_idx = U32_MAX_VAL;
    uint32_t flags = BRP0_BODY_FLAG_SOLID;
    uint32_t name_offset = 0;
    uint32_t name_len = 0;
    uint32_t face_start = 0;
    uint32_t loop_start = 0;
    uint32_t ce_start = 0;
    uint32_t edge_start = 0;
    uint32_t ctrl_start = 0;
    uint32_t knot_start = 0;
    uint32_t vert_start = 0;
    uint32_t idx_start = 0;
};

struct BodyOutputPtrs {
    BRP0_Body* bodies = nullptr;
    BRP0_Face* faces = nullptr;
    BRP0_Loop* loops = nullptr;
    BRP0_CoEdge* coedges = nullptr;
    BRP0_Edge* edges = nullptr;
    BRP0_Nurbs_Ctrl* nurbs_ctrls = nullptr;
    double* nurbs_knots = nullptr;
    BRP0_Mesh_Vertex* mesh_verts = nullptr;
    uint32_t* mesh_indices = nullptr;
};

inline void write_transformed_body_into_slice(
    const BodyOutputPtrs& dst,
    const BodySliceTarget& tgt,
    const CachedBodyData& src,
    const RigidTransform& xf
) {
    const uint32_t body_id = tgt.body_id;
    const uint32_t face_start = tgt.face_start;
    const uint32_t loop_start = tgt.loop_start;
    const uint32_t ce_start = tgt.ce_start;
    const uint32_t edge_start = tgt.edge_start;
    const uint32_t ctrl_start = tgt.ctrl_start;
    const uint32_t knot_start = tgt.knot_start;
    const uint32_t vert_start = tgt.vert_start;
    const uint32_t idx_start = tgt.idx_start;

    BRP0_Face* out_faces = dst.faces + face_start;
    BRP0_Loop* out_loops = dst.loops + loop_start;
    BRP0_CoEdge* out_coedges = dst.coedges + ce_start;
    BRP0_Edge* out_edges = dst.edges + edge_start;
    BRP0_Nurbs_Ctrl* out_ctrls = dst.nurbs_ctrls + ctrl_start;
    double* out_knots = dst.nurbs_knots + knot_start;
    BRP0_Mesh_Vertex* out_verts = dst.mesh_verts + vert_start;
    uint32_t* out_idxs = dst.mesh_indices + idx_start;

    const size_t n_faces = src.faces.size();
    const size_t n_loops = src.loops.size();
    const size_t n_coedges = src.coedges.size();
    const size_t n_edges = src.edges.size();
    const size_t n_ctrls = src.nurbs_ctrls.size();
    const size_t n_knots = src.nurbs_knots.size();
    const size_t n_verts = src.mesh_verts.size();
    const size_t n_idxs = src.mesh_indices.size();

    if (!xf.is_mirrored) {
        for (size_t i = 0; i < n_loops; ++i) {
            BRP0_Loop dl = src.loops[i];
            dl.face_id += face_start;
            dl.coedge_start += ce_start;
            out_loops[i] = dl;
        }
        for (size_t i = 0; i < n_coedges; ++i) {
            BRP0_CoEdge dce = src.coedges[i];
            dce.edge_id += edge_start;
            dce.loop_id += loop_start;
            out_coedges[i] = dce;
        }
        for (size_t i = 0; i < n_idxs; ++i) {
            out_idxs[i] = src.mesh_indices[i] + vert_start;
        }
    } else {
        // Mirrored reflection (det == -1):
        // - Reverse coedge order within every loop and toggle is_opposed_to_edge
        // - Swap triangle index winding (i0, i1, i2) -> (i0, i2, i1)
        for (size_t i = 0; i < n_coedges; ++i) {
            BRP0_CoEdge dce = src.coedges[i];
            dce.edge_id += edge_start;
            dce.loop_id += loop_start;
            dce.is_opposed_to_edge ^= 1u;
            out_coedges[i] = dce;
        }
        for (size_t i = 0; i < n_loops; ++i) {
            const BRP0_Loop& sl = src.loops[i];
            BRP0_Loop dl = sl;
            dl.face_id += face_start;
            dl.coedge_start += ce_start;
            out_loops[i] = dl;
            if (sl.coedge_count > 1 && static_cast<size_t>(sl.coedge_start) + sl.coedge_count <= n_coedges) {
                const uint32_t cs = sl.coedge_start;
                const uint32_t cnt = sl.coedge_count;
                for (uint32_t k = 0; k < cnt; ++k) {
                    BRP0_CoEdge dce = src.coedges[cs + (cnt - 1u - k)];
                    dce.edge_id += edge_start;
                    dce.loop_id += loop_start;
                    dce.is_opposed_to_edge ^= 1u;
                    out_coedges[cs + k] = dce;
                }
            }
        }
        size_t i = 0;
        for (; i + 2 < n_idxs; i += 3) {
            out_idxs[i + 0] = src.mesh_indices[i + 0] + vert_start;
            out_idxs[i + 1] = src.mesh_indices[i + 2] + vert_start;
            out_idxs[i + 2] = src.mesh_indices[i + 1] + vert_start;
        }
        for (; i < n_idxs; ++i) {
            out_idxs[i] = src.mesh_indices[i] + vert_start;
        }
    }

    if (n_knots > 0) {
        std::memcpy(out_knots, src.nurbs_knots.data(), n_knots * sizeof(double));
    }

    double bmin[3] = {
        std::numeric_limits<double>::infinity(),
        std::numeric_limits<double>::infinity(),
        std::numeric_limits<double>::infinity(),
    };
    double bmax[3] = {
        -std::numeric_limits<double>::infinity(),
        -std::numeric_limits<double>::infinity(),
        -std::numeric_limits<double>::infinity(),
    };
    bool has_bbox_pts = false;
    auto expand_bbox = [&](double x, double y, double z) {
        has_bbox_pts = true;
        if (x < bmin[0]) bmin[0] = x;
        if (y < bmin[1]) bmin[1] = y;
        if (z < bmin[2]) bmin[2] = z;
        if (x > bmax[0]) bmax[0] = x;
        if (y > bmax[1]) bmax[1] = y;
        if (z > bmax[2]) bmax[2] = z;
    };

    if (xf.is_identity) {
        for (size_t i = 0; i < n_faces; ++i) {
            BRP0_Face df = src.faces[i];
            df.body_id = body_id;
            df.loop_start += loop_start;
            df.mesh_index_start += idx_start;
            out_faces[i] = df;
        }
        for (size_t i = 0; i < n_edges; ++i) {
            BRP0_Edge de = src.edges[i];
            if (de.curve_type == CURVE_NURBS) {
                de.nurbs_ctrl_start += ctrl_start;
                de.nurbs_knot_start += knot_start;
            }
            out_edges[i] = de;
        }
        if (n_ctrls > 0) {
            std::memcpy(out_ctrls, src.nurbs_ctrls.data(), n_ctrls * sizeof(BRP0_Nurbs_Ctrl));
        }
        for (size_t i = 0; i < n_verts; ++i) {
            BRP0_Mesh_Vertex dmv = src.mesh_verts[i];
            dmv.face_id += face_start;
            dmv.body_id = body_id;
            out_verts[i] = dmv;
        }
        std::memcpy(bmin, src.bbox_min, sizeof(bmin));
        std::memcpy(bmax, src.bbox_max, sizeof(bmax));
        has_bbox_pts = true;
    } else {
        const bool mirror = xf.is_mirrored;
        for (size_t i = 0; i < n_faces; ++i) {
            const BRP0_Face& sf = src.faces[i];
            BRP0_Face df = sf;
            xf.transform_point(sf.origin, df.origin);
            xf.transform_vec(sf.normal, df.normal);
            xf.transform_vec(sf.u_axis, df.u_axis);
            xf.transform_vec(sf.v_axis, df.v_axis);
            if (mirror) {
                df.v_axis[0] = -df.v_axis[0];
                df.v_axis[1] = -df.v_axis[1];
                df.v_axis[2] = -df.v_axis[2];
            }
            df.body_id = body_id;
            df.loop_start += loop_start;
            df.mesh_index_start += idx_start;
            out_faces[i] = df;
        }
        for (size_t i = 0; i < n_edges; ++i) {
            const BRP0_Edge& se = src.edges[i];
            BRP0_Edge de = se;
            switch (se.curve_type) {
            case CURVE_LINE:
                xf.transform_point(se.p0, de.p0);
                xf.transform_point(se.p1, de.p1);
                if (n_verts == 0) {
                    expand_bbox(de.p0[0], de.p0[1], de.p0[2]);
                    expand_bbox(de.p1[0], de.p1[1], de.p1[2]);
                }
                break;
            case CURVE_ARC:
                xf.transform_point(se.p0, de.p0);
                xf.transform_vec(se.p1, de.p1);
                xf.transform_vec(se.p2, de.p2);
                if (mirror) {
                    de.p1[0] = -de.p1[0];
                    de.p1[1] = -de.p1[1];
                    de.p1[2] = -de.p1[2];
                }
                if (n_verts == 0) {
                    expand_bbox(de.p0[0] - de.radius, de.p0[1] - de.radius, de.p0[2] - de.radius);
                    expand_bbox(de.p0[0] + de.radius, de.p0[1] + de.radius, de.p0[2] + de.radius);
                }
                break;
            case CURVE_CIRCLE:
                xf.transform_point(se.p0, de.p0);
                xf.transform_vec(se.p1, de.p1);
                if (mirror) {
                    de.p1[0] = -de.p1[0];
                    de.p1[1] = -de.p1[1];
                    de.p1[2] = -de.p1[2];
                }
                if (n_verts == 0) {
                    expand_bbox(de.p0[0] - de.radius, de.p0[1] - de.radius, de.p0[2] - de.radius);
                    expand_bbox(de.p0[0] + de.radius, de.p0[1] + de.radius, de.p0[2] + de.radius);
                }
                break;
            case CURVE_ELLIPSE:
                xf.transform_point(se.p0, de.p0);
                xf.transform_vec(se.p1, de.p1);
                xf.transform_vec(se.p2, de.p2);
                if (mirror) {
                    de.p1[0] = -de.p1[0];
                    de.p1[1] = -de.p1[1];
                    de.p1[2] = -de.p1[2];
                }
                if (n_verts == 0) {
                    expand_bbox(de.p0[0] - de.radius, de.p0[1] - de.radius, de.p0[2] - de.radius);
                    expand_bbox(de.p0[0] + de.radius, de.p0[1] + de.radius, de.p0[2] + de.radius);
                }
                break;
            case CURVE_NURBS:
                de.nurbs_ctrl_start += ctrl_start;
                de.nurbs_knot_start += knot_start;
                break;
            }
            out_edges[i] = de;
        }
        for (size_t i = 0; i < n_ctrls; ++i) {
            BRP0_Nurbs_Ctrl dc = src.nurbs_ctrls[i];
            xf.transform_point(src.nurbs_ctrls[i].pos, dc.pos);
            if (n_verts == 0) {
                expand_bbox(dc.pos[0], dc.pos[1], dc.pos[2]);
            }
            out_ctrls[i] = dc;
        }
        if (n_verts > 0) {
            float mbmin0 = std::numeric_limits<float>::infinity();
            float mbmin1 = std::numeric_limits<float>::infinity();
            float mbmin2 = std::numeric_limits<float>::infinity();
            float mbmax0 = -std::numeric_limits<float>::infinity();
            float mbmax1 = -std::numeric_limits<float>::infinity();
            float mbmax2 = -std::numeric_limits<float>::infinity();
            const float ox = xf.origin_f[0], oy = xf.origin_f[1], oz = xf.origin_f[2];
            const float xx = xf.x_f[0], xy = xf.x_f[1], xz = xf.x_f[2];
            const float yx = xf.y_f[0], yy = xf.y_f[1], yz = xf.y_f[2];
            const float zx = xf.z_f[0], zy = xf.z_f[1], zz = xf.z_f[2];
            const BRP0_Mesh_Vertex* sv = src.mesh_verts.data();
            for (size_t i = 0; i < n_verts; ++i) {
                const float px = sv[i].pos[0], py = sv[i].pos[1], pz = sv[i].pos[2];
                const float nx = sv[i].normal[0], ny = sv[i].normal[1], nz = sv[i].normal[2];
                const float dx = ox + xx * px + yx * py + zx * pz;
                const float dy = oy + xy * px + yy * py + zy * pz;
                const float dz = oz + xz * px + yz * py + zz * pz;
                BRP0_Mesh_Vertex dmv;
                dmv.pos[0] = dx;
                dmv.pos[1] = dy;
                dmv.pos[2] = dz;
                dmv.normal[0] = xx * nx + yx * ny + zx * nz;
                dmv.normal[1] = xy * nx + yy * ny + zy * nz;
                dmv.normal[2] = xz * nx + yz * ny + zz * nz;
                dmv.face_id = sv[i].face_id + face_start;
                dmv.body_id = body_id;
                out_verts[i] = dmv;
                if (dx < mbmin0) mbmin0 = dx;
                if (dy < mbmin1) mbmin1 = dy;
                if (dz < mbmin2) mbmin2 = dz;
                if (dx > mbmax0) mbmax0 = dx;
                if (dy > mbmax1) mbmax1 = dy;
                if (dz > mbmax2) mbmax2 = dz;
            }
            bmin[0] = static_cast<double>(mbmin0);
            bmin[1] = static_cast<double>(mbmin1);
            bmin[2] = static_cast<double>(mbmin2);
            bmax[0] = static_cast<double>(mbmax0);
            bmax[1] = static_cast<double>(mbmax1);
            bmax[2] = static_cast<double>(mbmax2);
            has_bbox_pts = true;
        }
        if (!has_bbox_pts) {
            for (int mask = 0; mask < 8; ++mask) {
                const double local_pt[3] = {
                    (mask & 1) ? src.bbox_max[0] : src.bbox_min[0],
                    (mask & 2) ? src.bbox_max[1] : src.bbox_min[1],
                    (mask & 4) ? src.bbox_max[2] : src.bbox_min[2],
                };
                double wpt[3];
                xf.transform_point(local_pt, wpt);
                expand_bbox(wpt[0], wpt[1], wpt[2]);
            }
        }
    }

    if (!has_bbox_pts) {
        std::memset(bmin, 0, sizeof(bmin));
        std::memset(bmax, 0, sizeof(bmax));
    }

    BRP0_Body b{};
    std::memcpy(b.bbox_min, bmin, sizeof(b.bbox_min));
    std::memcpy(b.bbox_max, bmax, sizeof(b.bbox_max));
    b.face_start = face_start;
    b.face_count = static_cast<uint32_t>(n_faces);
    b.name_offset = tgt.name_offset;
    b.name_len = tgt.name_len;
    b.body_id = body_id;
    b.component_idx = tgt.comp_idx;
    b.node_idx = tgt.node_idx;
    b.flags = tgt.flags;
    dst.bodies[body_id] = b;
}

inline uint32_t emit_transformed_body(
    BRP0Builder& dst,
    const CachedBodyData& src,
    const RigidTransform& xf,
    const std::string& body_name,
    uint32_t comp_idx,
    uint32_t node_idx,
    uint32_t flags
) {
    BodySliceTarget tgt{};
    tgt.body_id = static_cast<uint32_t>(dst.bodies.size());
    tgt.comp_idx = comp_idx;
    tgt.node_idx = node_idx;
    tgt.flags = flags;
    dst.add_string(body_name, tgt.name_offset, tgt.name_len);
    tgt.face_start = static_cast<uint32_t>(dst.faces.size());
    tgt.loop_start = static_cast<uint32_t>(dst.loops.size());
    tgt.ce_start = static_cast<uint32_t>(dst.coedges.size());
    tgt.edge_start = static_cast<uint32_t>(dst.edges.size());
    tgt.ctrl_start = static_cast<uint32_t>(dst.nurbs_ctrls.size());
    tgt.knot_start = static_cast<uint32_t>(dst.nurbs_knots.size());
    tgt.vert_start = static_cast<uint32_t>(dst.mesh_verts.size());
    tgt.idx_start = static_cast<uint32_t>(dst.mesh_indices.size());

    // Geometric growth helper (avoids MSVC exact-reserve O(N^2) reallocation bug!)
    auto grow_append = [](auto& vec, size_t add) {
        const size_t need = vec.size() + add;
        if (need > vec.capacity()) {
            const size_t cap = std::max<size_t>(need, std::max<size_t>(vec.capacity() * 2, 64));
            vec.reserve(cap);
        }
        vec.resize(need);
    };

    grow_append(dst.bodies, 1);
    grow_append(dst.faces, src.faces.size());
    grow_append(dst.loops, src.loops.size());
    grow_append(dst.coedges, src.coedges.size());
    grow_append(dst.edges, src.edges.size());
    grow_append(dst.nurbs_ctrls, src.nurbs_ctrls.size());
    grow_append(dst.nurbs_knots, src.nurbs_knots.size());
    grow_append(dst.mesh_verts, src.mesh_verts.size());
    grow_append(dst.mesh_indices, src.mesh_indices.size());

    BodyOutputPtrs ptrs{
        dst.bodies.data(),
        dst.faces.data(),
        dst.loops.data(),
        dst.coedges.data(),
        dst.edges.data(),
        dst.nurbs_ctrls.data(),
        dst.nurbs_knots.data(),
        dst.mesh_verts.data(),
        dst.mesh_indices.data(),
    };
    write_transformed_body_into_slice(ptrs, tgt, src, xf);
    return tgt.body_id;
}

// --- Persistent Worker Pool + Direct-to-Payload Parallel Serializer ---

class ParallelPool {
  public:
    explicit ParallelPool(size_t num_threads = 0) {
        if (num_threads == 0) {
            const unsigned hc = std::thread::hardware_concurrency();
            num_threads = (hc > 1) ? std::min<size_t>(hc, 16) : 1;
        }
        const size_t bg_workers = (num_threads > 1) ? (num_threads - 1) : 0;
        workers_.reserve(bg_workers);
        for (size_t i = 0; i < bg_workers; ++i) {
            workers_.emplace_back([this]() { worker_loop(); });
        }
    }

    ~ParallelPool() {
        shutdown();
    }

    ParallelPool(const ParallelPool&) = delete;
    ParallelPool& operator=(const ParallelPool&) = delete;

    size_t thread_count() const {
        return workers_.size() + 1;
    }

    void shutdown() {
        {
            std::lock_guard<std::mutex> lk(mu_);
            if (stopping_) return;
            stopping_ = true;
        }
        cv_work_.notify_all();
        for (std::thread& t : workers_) {
            if (t.joinable()) t.join();
        }
        workers_.clear();
    }

    template <typename Fn>
    void parallel_for_chunks(size_t total, size_t chunk_size, Fn&& fn) {
        if (total == 0) return;
        if (workers_.empty() || total <= chunk_size) {
            fn(0, total);
            return;
        }
        std::function<void(size_t, size_t)> task(fn);
        {
            std::lock_guard<std::mutex> lk(mu_);
            active_fn_ = &task;
            total_items_ = total;
            chunk_size_ = std::max<size_t>(1, chunk_size);
            next_index_.store(0, std::memory_order_relaxed);
            active_workers_ = workers_.size();
            ++generation_;
        }
        cv_work_.notify_all();

        // Calling thread participates as lane 0
        run_chunks(task, total, std::max<size_t>(1, chunk_size));

        std::unique_lock<std::mutex> lk(mu_);
        cv_done_.wait(lk, [&]() { return active_workers_ == 0; });
        active_fn_ = nullptr;
    }

  private:
    void run_chunks(const std::function<void(size_t, size_t)>& fn, size_t total, size_t chunk) {
        for (;;) {
            const size_t begin = next_index_.fetch_add(chunk, std::memory_order_relaxed);
            if (begin >= total) break;
            const size_t end = std::min<size_t>(begin + chunk, total);
            fn(begin, end);
        }
    }

    void worker_loop() {
        uint64_t seen_gen = 0;
        for (;;) {
            const std::function<void(size_t, size_t)>* fn = nullptr;
            size_t total = 0;
            size_t chunk = 1;
            {
                std::unique_lock<std::mutex> lk(mu_);
                cv_work_.wait(lk, [&]() { return stopping_ || generation_ != seen_gen; });
                if (stopping_) return;
                seen_gen = generation_;
                fn = active_fn_;
                total = total_items_;
                chunk = chunk_size_;
            }
            if (fn) {
                run_chunks(*fn, total, chunk);
            }
            {
                std::lock_guard<std::mutex> lk(mu_);
                if (--active_workers_ == 0) {
                    cv_done_.notify_one();
                }
            }
        }
    }

    std::mutex mu_;
    std::condition_variable cv_work_;
    std::condition_variable cv_done_;
    std::vector<std::thread> workers_;
    const std::function<void(size_t, size_t)>* active_fn_ = nullptr;
    std::atomic<size_t> next_index_{0};
    size_t total_items_ = 0;
    size_t chunk_size_ = 1;
    size_t active_workers_ = 0;
    uint64_t generation_ = 0;
    bool stopping_ = false;
};

struct ParallelBodyJob {
    const CachedBodyData* src = nullptr;
    RigidTransform xf;
    std::string body_name;
    uint32_t comp_idx = U32_MAX_VAL;
    uint32_t node_idx = U32_MAX_VAL;
    uint32_t flags = BRP0_BODY_FLAG_SOLID;
};

struct ParallelComponentDesc {
    std::string token;
    std::string name;
    uint32_t flat_body_id = U32_MAX_VAL;
    uint32_t score_body_start = 0;
    uint32_t score_body_count = 0;
    uint32_t visible_qty = 1;
    uint32_t flags = 0;
};

struct ParallelNodeDesc {
    uint32_t parent_node = U32_MAX_VAL;
    uint32_t component_idx = U32_MAX_VAL;
    uint32_t display_body_id = U32_MAX_VAL;
    std::string name;
    uint32_t depth = 0;
    uint32_t flags = 0;
};

inline std::vector<uint8_t> serialize_jobs_parallel(
    const std::vector<ParallelBodyJob>& body_jobs,
    const std::vector<ParallelComponentDesc>& comp_descs,
    const std::vector<ParallelNodeDesc>& node_descs,
    ParallelPool* pool
) {
    const size_t n_bodies = body_jobs.size();
    const size_t n_comps = comp_descs.size();
    const size_t n_nodes = node_descs.size();

    std::vector<BodySliceTarget> targets(n_bodies);
    uint32_t total_faces = 0;
    uint32_t total_loops = 0;
    uint32_t total_coedges = 0;
    uint32_t total_edges = 0;
    uint32_t total_ctrls = 0;
    uint32_t total_knots = 0;
    uint32_t total_verts = 0;
    uint32_t total_idxs = 0;
    uint32_t total_str_bytes = 0;

    for (size_t i = 0; i < n_bodies; ++i) {
        const ParallelBodyJob& job = body_jobs[i];
        const CachedBodyData& src = *job.src;
        BodySliceTarget& t = targets[i];
        t.body_id = static_cast<uint32_t>(i);
        t.comp_idx = job.comp_idx;
        t.node_idx = job.node_idx;
        t.flags = job.flags;
        t.name_offset = total_str_bytes;
        t.name_len = static_cast<uint32_t>(job.body_name.size());
        total_str_bytes += t.name_len;

        t.face_start = total_faces;
        t.loop_start = total_loops;
        t.ce_start = total_coedges;
        t.edge_start = total_edges;
        t.ctrl_start = total_ctrls;
        t.knot_start = total_knots;
        t.vert_start = total_verts;
        t.idx_start = total_idxs;

        total_faces += static_cast<uint32_t>(src.faces.size());
        total_loops += static_cast<uint32_t>(src.loops.size());
        total_coedges += static_cast<uint32_t>(src.coedges.size());
        total_edges += static_cast<uint32_t>(src.edges.size());
        total_ctrls += static_cast<uint32_t>(src.nurbs_ctrls.size());
        total_knots += static_cast<uint32_t>(src.nurbs_knots.size());
        total_verts += static_cast<uint32_t>(src.mesh_verts.size());
        total_idxs += static_cast<uint32_t>(src.mesh_indices.size());
    }

    std::vector<uint32_t> comp_tok_off(n_comps, 0);
    std::vector<uint32_t> comp_name_off(n_comps, 0);
    for (size_t i = 0; i < n_comps; ++i) {
        comp_tok_off[i] = total_str_bytes;
        total_str_bytes += static_cast<uint32_t>(comp_descs[i].token.size());
        comp_name_off[i] = total_str_bytes;
        total_str_bytes += static_cast<uint32_t>(comp_descs[i].name.size());
    }

    std::vector<uint32_t> node_name_off(n_nodes, 0);
    for (size_t i = 0; i < n_nodes; ++i) {
        node_name_off[i] = total_str_bytes;
        total_str_bytes += static_cast<uint32_t>(node_descs[i].name.size());
    }

    uint64_t cursor = align_up_8(sizeof(BRP0_Header));
    const uint64_t comps_bytes = static_cast<uint64_t>(n_comps) * sizeof(BRP0_Component);
    const uint64_t nodes_bytes = static_cast<uint64_t>(n_nodes) * sizeof(BRP0_Node);
    const uint64_t bodies_bytes = static_cast<uint64_t>(n_bodies) * sizeof(BRP0_Body);
    const uint64_t faces_bytes = static_cast<uint64_t>(total_faces) * sizeof(BRP0_Face);
    const uint64_t loops_bytes = static_cast<uint64_t>(total_loops) * sizeof(BRP0_Loop);
    const uint64_t coedges_bytes = static_cast<uint64_t>(total_coedges) * sizeof(BRP0_CoEdge);
    const uint64_t edges_bytes = static_cast<uint64_t>(total_edges) * sizeof(BRP0_Edge);
    const uint64_t ctrls_bytes = static_cast<uint64_t>(total_ctrls) * sizeof(BRP0_Nurbs_Ctrl);
    const uint64_t knots_bytes = static_cast<uint64_t>(total_knots) * sizeof(double);
    const uint64_t mverts_bytes = static_cast<uint64_t>(total_verts) * sizeof(BRP0_Mesh_Vertex);
    const uint64_t midxs_bytes = static_cast<uint64_t>(total_idxs) * sizeof(uint32_t);
    const uint64_t strs_bytes = static_cast<uint64_t>(total_str_bytes);

    const uint64_t comps_off = cursor; cursor = align_up_8(cursor + comps_bytes);
    const uint64_t nodes_off = cursor; cursor = align_up_8(cursor + nodes_bytes);
    const uint64_t bodies_off = cursor; cursor = align_up_8(cursor + bodies_bytes);
    const uint64_t faces_off = cursor; cursor = align_up_8(cursor + faces_bytes);
    const uint64_t loops_off = cursor; cursor = align_up_8(cursor + loops_bytes);
    const uint64_t coedges_off = cursor; cursor = align_up_8(cursor + coedges_bytes);
    const uint64_t edges_off = cursor; cursor = align_up_8(cursor + edges_bytes);
    const uint64_t ctrls_off = cursor; cursor = align_up_8(cursor + ctrls_bytes);
    const uint64_t knots_off = cursor; cursor = align_up_8(cursor + knots_bytes);
    const uint64_t mverts_off = cursor; cursor = align_up_8(cursor + mverts_bytes);
    const uint64_t midxs_off = cursor; cursor = align_up_8(cursor + midxs_bytes);
    const uint64_t strs_off = cursor; cursor = align_up_8(cursor + strs_bytes);

    // Single allocation of final wire buffer; zero only tail alignment pad bytes
    std::vector<uint8_t> out(static_cast<size_t>(cursor));
    auto zero_pad = [&](uint64_t end_unaligned) {
        const uint64_t end_aligned = align_up_8(end_unaligned);
        if (end_aligned > end_unaligned) {
            std::memset(out.data() + end_unaligned, 0, static_cast<size_t>(end_aligned - end_unaligned));
        }
    };
    zero_pad(midxs_off + midxs_bytes);
    zero_pad(strs_off + strs_bytes);

    BRP0_Header hdr{};
    hdr.magic = BRP0_MAGIC;
    hdr.version = BRP0_VERSION;
    hdr.total_bytes = cursor;
    hdr.components_offset = comps_off;
    hdr.nodes_offset = nodes_off;
    hdr.bodies_offset = bodies_off;
    hdr.faces_offset = faces_off;
    hdr.loops_offset = loops_off;
    hdr.coedges_offset = coedges_off;
    hdr.edges_offset = edges_off;
    hdr.nurbs_ctrl_offset = ctrls_off;
    hdr.nurbs_knot_offset = knots_off;
    hdr.mesh_verts_offset = mverts_off;
    hdr.mesh_idxs_offset = midxs_off;
    hdr.strings_offset = strs_off;
    hdr.flags = 0;
    hdr.component_count = static_cast<uint32_t>(n_comps);
    hdr.node_count = static_cast<uint32_t>(n_nodes);
    hdr.body_count = static_cast<uint32_t>(n_bodies);
    hdr.face_count = total_faces;
    hdr.loop_count = total_loops;
    hdr.coedge_count = total_coedges;
    hdr.edge_count = total_edges;
    hdr.nurbs_ctrl_count = total_ctrls;
    hdr.nurbs_knot_count = total_knots;
    hdr.mesh_vert_count = total_verts;
    hdr.mesh_index_count = total_idxs;
    hdr.strings_bytes = total_str_bytes;
    std::memcpy(out.data(), &hdr, sizeof(hdr));

    // Write components, nodes, and string table directly
    char* str_base = reinterpret_cast<char*>(out.data() + strs_off);
    for (size_t i = 0; i < n_bodies; ++i) {
        const std::string& nm = body_jobs[i].body_name;
        if (!nm.empty()) {
            std::memcpy(str_base + targets[i].name_offset, nm.data(), nm.size());
        }
    }
    auto* comps_ptr = reinterpret_cast<BRP0_Component*>(out.data() + comps_off);
    for (size_t i = 0; i < n_comps; ++i) {
        const ParallelComponentDesc& cd = comp_descs[i];
        if (!cd.token.empty()) std::memcpy(str_base + comp_tok_off[i], cd.token.data(), cd.token.size());
        if (!cd.name.empty()) std::memcpy(str_base + comp_name_off[i], cd.name.data(), cd.name.size());
        BRP0_Component c{};
        c.token_offset = comp_tok_off[i];
        c.token_len = static_cast<uint32_t>(cd.token.size());
        c.name_offset = comp_name_off[i];
        c.name_len = static_cast<uint32_t>(cd.name.size());
        c.flat_body_id = cd.flat_body_id;
        c.score_body_start = cd.score_body_start;
        c.score_body_count = cd.score_body_count;
        c.visible_qty = cd.visible_qty;
        c.flags = cd.flags;
        comps_ptr[i] = c;
    }
    auto* nodes_ptr = reinterpret_cast<BRP0_Node*>(out.data() + nodes_off);
    for (size_t i = 0; i < n_nodes; ++i) {
        const ParallelNodeDesc& nd = node_descs[i];
        if (!nd.name.empty()) std::memcpy(str_base + node_name_off[i], nd.name.data(), nd.name.size());
        BRP0_Node n{};
        n.parent_node = nd.parent_node;
        n.component_idx = nd.component_idx;
        n.display_body_id = nd.display_body_id;
        n.name_offset = node_name_off[i];
        n.name_len = static_cast<uint32_t>(nd.name.size());
        n.depth = nd.depth;
        n.flags = nd.flags;
        nodes_ptr[i] = n;
    }

    // Parallel transform & write of all bodies directly into disjoint slices of `out`
    BodyOutputPtrs ptrs{
        reinterpret_cast<BRP0_Body*>(out.data() + bodies_off),
        reinterpret_cast<BRP0_Face*>(out.data() + faces_off),
        reinterpret_cast<BRP0_Loop*>(out.data() + loops_off),
        reinterpret_cast<BRP0_CoEdge*>(out.data() + coedges_off),
        reinterpret_cast<BRP0_Edge*>(out.data() + edges_off),
        reinterpret_cast<BRP0_Nurbs_Ctrl*>(out.data() + ctrls_off),
        reinterpret_cast<double*>(out.data() + knots_off),
        reinterpret_cast<BRP0_Mesh_Vertex*>(out.data() + mverts_off),
        reinterpret_cast<uint32_t*>(out.data() + midxs_off),
    };

    auto run_range = [&](size_t begin, size_t end) {
        for (size_t i = begin; i < end; ++i) {
            write_transformed_body_into_slice(ptrs, targets[i], *body_jobs[i].src, body_jobs[i].xf);
        }
    };

    if (pool && n_bodies >= 8) {
        const size_t chunk = std::max<size_t>(1, std::min<size_t>(16, n_bodies / (pool->thread_count() * 4 + 1)));
        pool->parallel_for_chunks(n_bodies, chunk, run_range);
    } else {
        run_range(0, n_bodies);
    }

    return out;
}

// --- Persistent Flat Binary Disk Cache for Extracted Components ---

constexpr uint32_t COMP_CACHE_MAGIC = 0x43435050u; // "PPCC"
constexpr uint32_t COMP_CACHE_VERSION = 1u;
constexpr size_t COMP_CACHE_MAX_BYTES = 256ull * 1024ull * 1024ull;

inline bool write_pod_vec_cache(std::vector<uint8_t>& buf, const void* data, size_t count, size_t elem_size) {
    const uint32_t cnt32 = static_cast<uint32_t>(count);
    const size_t old = buf.size();
    const size_t bytes = count * elem_size;
    if (old + sizeof(uint32_t) + bytes > COMP_CACHE_MAX_BYTES) return false;
    buf.resize(old + sizeof(uint32_t) + bytes);
    std::memcpy(buf.data() + old, &cnt32, sizeof(uint32_t));
    if (bytes > 0) {
        std::memcpy(buf.data() + old + sizeof(uint32_t), data, bytes);
    }
    return true;
}

inline bool write_str_cache(std::vector<uint8_t>& buf, const std::string& s) {
    return write_pod_vec_cache(buf, s.data(), s.size(), 1);
}

inline bool write_body_cache(std::vector<uint8_t>& buf, const CachedBodyData& b) {
    const uint8_t valid = b.valid ? 1u : 0u;
    buf.push_back(valid);
    if (!valid) return true;
    if (!write_str_cache(buf, b.body_name)) return false;
    if (!write_str_cache(buf, b.revision_id)) return false;
    const size_t old = buf.size();
    if (old + 6 * sizeof(double) > COMP_CACHE_MAX_BYTES) return false;
    buf.resize(old + 6 * sizeof(double));
    std::memcpy(buf.data() + old, b.bbox_min, 3 * sizeof(double));
    std::memcpy(buf.data() + old + 3 * sizeof(double), b.bbox_max, 3 * sizeof(double));
    return write_pod_vec_cache(buf, b.faces.data(), b.faces.size(), sizeof(BRP0_Face)) &&
           write_pod_vec_cache(buf, b.loops.data(), b.loops.size(), sizeof(BRP0_Loop)) &&
           write_pod_vec_cache(buf, b.coedges.data(), b.coedges.size(), sizeof(BRP0_CoEdge)) &&
           write_pod_vec_cache(buf, b.edges.data(), b.edges.size(), sizeof(BRP0_Edge)) &&
           write_pod_vec_cache(buf, b.nurbs_ctrls.data(), b.nurbs_ctrls.size(), sizeof(BRP0_Nurbs_Ctrl)) &&
           write_pod_vec_cache(buf, b.nurbs_knots.data(), b.nurbs_knots.size(), sizeof(double)) &&
           write_pod_vec_cache(buf, b.mesh_verts.data(), b.mesh_verts.size(), sizeof(BRP0_Mesh_Vertex)) &&
           write_pod_vec_cache(buf, b.mesh_indices.data(), b.mesh_indices.size(), sizeof(uint32_t));
}

inline std::vector<uint8_t> serialize_component_cache(
    const std::unordered_map<std::string, CachedComponentData>& cache
) {
    std::vector<uint8_t> buf;
    buf.reserve(1024 * 1024);
    const uint32_t hdr[4] = {COMP_CACHE_MAGIC, COMP_CACHE_VERSION, 0u, 0u};
    buf.resize(sizeof(hdr));
    std::memcpy(buf.data(), hdr, sizeof(hdr));

    uint32_t written = 0;
    for (const auto& kv : cache) {
        const size_t checkpoint = buf.size();
        const CachedComponentData& e = kv.second;
        bool ok = write_str_cache(buf, kv.first) &&
                  write_str_cache(buf, e.comp_revision_id);
        if (ok) {
            buf.push_back(e.is_sheet_metal ? 1u : 0u);
            ok = write_str_cache(buf, e.display_rev_id) &&
                 write_str_cache(buf, e.flat_rev_id);
        }
        if (ok) {
            const uint32_t scnt = static_cast<uint32_t>(e.score_rev_ids.size());
            const size_t old = buf.size();
            buf.resize(old + sizeof(uint32_t));
            std::memcpy(buf.data() + old, &scnt, sizeof(uint32_t));
            for (const std::string& sr : e.score_rev_ids) {
                if (!write_str_cache(buf, sr)) { ok = false; break; }
            }
        }
        if (ok) ok = write_body_cache(buf, e.display_body);
        if (ok) ok = write_body_cache(buf, e.flat_body);
        if (ok) {
            const uint32_t sbcnt = static_cast<uint32_t>(e.score_bodies.size());
            const size_t old = buf.size();
            buf.resize(old + sizeof(uint32_t));
            std::memcpy(buf.data() + old, &sbcnt, sizeof(uint32_t));
            for (const CachedBodyData& sb : e.score_bodies) {
                if (!write_body_cache(buf, sb)) { ok = false; break; }
            }
        }
        if (!ok) {
            buf.resize(checkpoint);
            break;
        }
        ++written;
    }
    std::memcpy(buf.data() + 2 * sizeof(uint32_t), &written, sizeof(uint32_t));
    return buf;
}

struct CacheReader {
    const uint8_t* ptr = nullptr;
    size_t size = 0;
    size_t pos = 0;

    bool read_bytes(void* dst, size_t n) {
        if (n > size - pos) return false;
        if (n > 0) std::memcpy(dst, ptr + pos, n);
        pos += n;
        return true;
    }
    bool read_u8(uint8_t& v) { return read_bytes(&v, 1); }
    bool read_u32(uint32_t& v) { return read_bytes(&v, sizeof(uint32_t)); }
    bool read_str(std::string& s) {
        uint32_t len = 0;
        if (!read_u32(len) || len > size - pos) return false;
        s.assign(reinterpret_cast<const char*>(ptr + pos), len);
        pos += len;
        return true;
    }
    template <typename T>
    bool read_pod_vec(std::vector<T>& v) {
        uint32_t cnt = 0;
        if (!read_u32(cnt)) return false;
        const size_t bytes = static_cast<size_t>(cnt) * sizeof(T);
        if (bytes > size - pos) return false;
        v.resize(cnt);
        if (bytes > 0) std::memcpy(v.data(), ptr + pos, bytes);
        pos += bytes;
        return true;
    }
    bool read_body(CachedBodyData& b) {
        uint8_t valid = 0;
        if (!read_u8(valid)) return false;
        b.valid = (valid != 0);
        if (!b.valid) return true;
        if (!read_str(b.body_name) || !read_str(b.revision_id)) return false;
        if (!read_bytes(b.bbox_min, 3 * sizeof(double))) return false;
        if (!read_bytes(b.bbox_max, 3 * sizeof(double))) return false;
        return read_pod_vec(b.faces) &&
               read_pod_vec(b.loops) &&
               read_pod_vec(b.coedges) &&
               read_pod_vec(b.edges) &&
               read_pod_vec(b.nurbs_ctrls) &&
               read_pod_vec(b.nurbs_knots) &&
               read_pod_vec(b.mesh_verts) &&
               read_pod_vec(b.mesh_indices);
    }
};

inline bool deserialize_component_cache(
    const uint8_t* data,
    size_t size,
    std::unordered_map<std::string, CachedComponentData>& out_cache
) {
    if (!data || size < 4 * sizeof(uint32_t) || size > COMP_CACHE_MAX_BYTES) return false;
    CacheReader r{data, size, 0};
    uint32_t magic = 0, version = 0, count = 0, reserved = 0;
    if (!r.read_u32(magic) || !r.read_u32(version) || !r.read_u32(count) || !r.read_u32(reserved)) return false;
    if (magic != COMP_CACHE_MAGIC || version != COMP_CACHE_VERSION || count > 100000u) return false;

    std::unordered_map<std::string, CachedComponentData> loaded;
    loaded.reserve(count);
    for (uint32_t i = 0; i < count; ++i) {
        std::string token;
        CachedComponentData e;
        uint8_t is_sm = 0;
        if (!r.read_str(token) || !r.read_str(e.comp_revision_id) || !r.read_u8(is_sm) ||
            !r.read_str(e.display_rev_id) || !r.read_str(e.flat_rev_id)) {
            return false;
        }
        e.is_sheet_metal = (is_sm != 0);
        uint32_t scnt = 0;
        if (!r.read_u32(scnt) || scnt > 1024u) return false;
        e.score_rev_ids.resize(scnt);
        for (uint32_t si = 0; si < scnt; ++si) {
            if (!r.read_str(e.score_rev_ids[si])) return false;
        }
        if (!r.read_body(e.display_body) || !r.read_body(e.flat_body)) return false;
        uint32_t sbcnt = 0;
        if (!r.read_u32(sbcnt) || sbcnt > 1024u) return false;
        e.score_bodies.resize(sbcnt);
        for (uint32_t si = 0; si < sbcnt; ++si) {
            if (!r.read_body(e.score_bodies[si])) return false;
        }
        loaded.emplace(std::move(token), std::move(e));
    }
    out_cache = std::move(loaded);
    return true;
}

inline bool save_component_cache_file(
    const std::string& path,
    const std::vector<uint8_t>& blob
) {
    if (path.empty() || blob.empty()) return false;
    const std::string tmp_path = path + ".tmp";
    {
        std::ofstream ofs(tmp_path, std::ios::binary | std::ios::trunc);
        if (!ofs) return false;
        ofs.write(reinterpret_cast<const char*>(blob.data()), static_cast<std::streamsize>(blob.size()));
        if (!ofs.good()) return false;
    }
#ifdef _WIN32
    return MoveFileExA(tmp_path.c_str(), path.c_str(), MOVEFILE_REPLACE_EXISTING | MOVEFILE_WRITE_THROUGH) != 0;
#else
    return std::rename(tmp_path.c_str(), path.c_str()) == 0;
#endif
}

inline bool load_component_cache_file(
    const std::string& path,
    std::unordered_map<std::string, CachedComponentData>& out_cache
) {
    if (path.empty()) return false;
    std::ifstream ifs(path, std::ios::binary | std::ios::ate);
    if (!ifs) return false;
    const std::streamoff fsize = ifs.tellg();
    if (fsize < static_cast<std::streamoff>(4 * sizeof(uint32_t)) ||
        static_cast<size_t>(fsize) > COMP_CACHE_MAX_BYTES) {
        return false;
    }
    std::vector<uint8_t> raw(static_cast<size_t>(fsize));
    ifs.seekg(0, std::ios::beg);
    if (!ifs.read(reinterpret_cast<char*>(raw.data()), fsize)) return false;
    return deserialize_component_cache(raw.data(), raw.size(), out_cache);
}

#ifdef _WIN32

inline std::string get_default_cache_path() {
    char* local_app = nullptr;
    size_t len = 0;
    if (_dupenv_s(&local_app, &len, "LOCALAPPDATA") == 0 && local_app != nullptr) {
        std::string dir(local_app);
        std::free(local_app);
        if (!dir.empty()) {
            dir += "\\PlyPilot";
            CreateDirectoryA(dir.c_str(), nullptr);
            return dir + "\\comp_cache_v1.bin";
        }
    }
    return std::string{};
}

struct HttpPostResult {
    bool ok = false;
    int status_code = 0;
    std::string response_body;
    std::string error_msg;
};

inline bool parse_http_url(
    const std::string& url,
    std::string& out_host,
    std::string& out_port,
    std::string& out_path
) {
    const std::string prefix = "http://";
    size_t pos = 0;
    if (url.size() >= prefix.size()) {
        bool match = true;
        for (size_t i = 0; i < prefix.size(); ++i) {
            char c = url[i];
            if (c >= 'A' && c <= 'Z') c = static_cast<char>(c - 'A' + 'a');
            if (c != prefix[i]) {
                match = false;
                break;
            }
        }
        if (match) pos = prefix.size();
    }

    const size_t slash = url.find('/', pos);
    const std::string authority = (slash == std::string::npos) ? url.substr(pos) : url.substr(pos, slash - pos);
    out_path = (slash == std::string::npos) ? "/" : url.substr(slash);

    if (authority.empty()) return false;
    const size_t colon = authority.rfind(':');
    if (colon != std::string::npos) {
        out_host = authority.substr(0, colon);
        out_port = authority.substr(colon + 1);
    } else {
        out_host = authority;
        out_port = "80";
    }
    return !out_host.empty() && !out_port.empty();
}

inline HttpPostResult http_post_brp0_win32(
    const uint8_t* payload,
    size_t payload_size,
    const std::string& url = DEFAULT_SERVER_URL,
    const std::string& design_name = "Fusion360Design",
    int timeout_ms = 10000
) {
    HttpPostResult res;

    std::string host, port, path;
    if (!parse_http_url(url, host, port, path)) {
        res.error_msg = "Invalid HTTP URL: " + url;
        return res;
    }

    WSADATA wsa{};
    if (WSAStartup(MAKEWORD(2, 2), &wsa) != 0) {
        res.error_msg = "WSAStartup failed";
        return res;
    }
    struct WsaGuard {
        ~WsaGuard() { WSACleanup(); }
    } wsa_guard;

    SOCKET sock = INVALID_SOCKET;
    in_addr ipv4_addr{};
    if (inet_pton(AF_INET, host.c_str(), &ipv4_addr) == 1) {
        sock = socket(AF_INET, SOCK_STREAM, IPPROTO_TCP);
        if (sock != INVALID_SOCKET) {
            BOOL nodelay = TRUE;
            setsockopt(sock, IPPROTO_TCP, TCP_NODELAY, reinterpret_cast<const char*>(&nodelay), sizeof(nodelay));
            int sndbuf = 4 * 1024 * 1024;
            setsockopt(sock, SOL_SOCKET, SO_SNDBUF, reinterpret_cast<const char*>(&sndbuf), sizeof(sndbuf));
            DWORD tv = static_cast<DWORD>(timeout_ms);
            setsockopt(sock, SOL_SOCKET, SO_SNDTIMEO, reinterpret_cast<const char*>(&tv), sizeof(tv));
            setsockopt(sock, SOL_SOCKET, SO_RCVTIMEO, reinterpret_cast<const char*>(&tv), sizeof(tv));
            sockaddr_in sa{};
            sa.sin_family = AF_INET;
            sa.sin_addr = ipv4_addr;
            sa.sin_port = htons(static_cast<unsigned short>(std::atoi(port.c_str())));
            if (connect(sock, reinterpret_cast<const sockaddr*>(&sa), sizeof(sa)) != 0) {
                closesocket(sock);
                sock = INVALID_SOCKET;
            }
        }
    } else {
        addrinfo hints{};
        hints.ai_family = AF_UNSPEC;
        hints.ai_socktype = SOCK_STREAM;
        hints.ai_protocol = IPPROTO_TCP;

        addrinfo* addrs = nullptr;
        if (getaddrinfo(host.c_str(), port.c_str(), &hints, &addrs) != 0 || !addrs) {
            res.error_msg = "Could not resolve host " + host + ":" + port;
            return res;
        }

        for (addrinfo* rp = addrs; rp != nullptr; rp = rp->ai_next) {
            sock = socket(rp->ai_family, rp->ai_socktype, rp->ai_protocol);
            if (sock == INVALID_SOCKET) continue;
            BOOL nodelay = TRUE;
            setsockopt(sock, IPPROTO_TCP, TCP_NODELAY, reinterpret_cast<const char*>(&nodelay), sizeof(nodelay));
            int sndbuf = 4 * 1024 * 1024;
            setsockopt(sock, SOL_SOCKET, SO_SNDBUF, reinterpret_cast<const char*>(&sndbuf), sizeof(sndbuf));
            DWORD tv = static_cast<DWORD>(timeout_ms);
            setsockopt(sock, SOL_SOCKET, SO_SNDTIMEO, reinterpret_cast<const char*>(&tv), sizeof(tv));
            setsockopt(sock, SOL_SOCKET, SO_RCVTIMEO, reinterpret_cast<const char*>(&tv), sizeof(tv));
            if (connect(sock, rp->ai_addr, static_cast<int>(rp->ai_addrlen)) == 0) {
                break;
            }
            closesocket(sock);
            sock = INVALID_SOCKET;
        }
        freeaddrinfo(addrs);
    }

    if (sock == INVALID_SOCKET) {
        res.error_msg = "Could not connect to Ply-Pilot server at " + url;
        return res;
    }

    struct SockGuard {
        SOCKET s;
        ~SockGuard() {
            if (s != INVALID_SOCKET) closesocket(s);
        }
    } sock_guard{sock};

    std::string safe_name;
    safe_name.reserve(design_name.size());
    for (char ch : design_name) {
        if (ch != '\r' && ch != '\n') safe_name.push_back(ch);
    }
    if (safe_name.empty()) safe_name = "Fusion360Design";

    char hdr_buf[1024];
    const int hdr_len = std::snprintf(
        hdr_buf,
        sizeof(hdr_buf),
        "POST %s HTTP/1.1\r\n"
        "Host: %s:%s\r\n"
        "Content-Type: application/octet-stream\r\n"
        "X-Design-Name: %s\r\n"
        "X-BRP0-Version: %u\r\n"
        "Content-Length: %llu\r\n"
        "Connection: close\r\n\r\n",
        path.c_str(),
        host.c_str(),
        port.c_str(),
        safe_name.c_str(),
        BRP0_VERSION,
        static_cast<unsigned long long>(payload_size)
    );
    if (hdr_len <= 0 || hdr_len >= static_cast<int>(sizeof(hdr_buf))) {
        res.error_msg = "HTTP header buffer overflow";
        return res;
    }

    auto send_all = [&](const char* data, size_t len) -> bool {
        size_t sent = 0;
        while (sent < len) {
            const int chunk = static_cast<int>(std::min<size_t>(len - sent, 1u << 20));
            const int n = send(sock, data + sent, chunk, 0);
            if (n <= 0) return false;
            sent += static_cast<size_t>(n);
        }
        return true;
    };

    if (!send_all(hdr_buf, static_cast<size_t>(hdr_len)) ||
        (payload_size > 0 && !send_all(reinterpret_cast<const char*>(payload), payload_size))) {
        res.error_msg = "Socket send failed";
        return res;
    }

    std::string raw_resp;
    char tmp[4096];
    for (;;) {
        const int n = recv(sock, tmp, sizeof(tmp), 0);
        if (n <= 0) break;
        raw_resp.append(tmp, static_cast<size_t>(n));
    }

    const size_t sep = raw_resp.find("\r\n\r\n");
    if (sep == std::string::npos) {
        res.error_msg = "Malformed HTTP response from server";
        return res;
    }

    const size_t line_end = raw_resp.find("\r\n");
    const std::string status_line = raw_resp.substr(0, line_end);
    const size_t sp1 = status_line.find(' ');
    if (sp1 == std::string::npos) {
        res.error_msg = "Invalid HTTP status line: " + status_line;
        return res;
    }
    res.status_code = std::atoi(status_line.c_str() + sp1 + 1);
    res.response_body = raw_resp.substr(sep + 4);
    res.ok = (res.status_code >= 200 && res.status_code < 300);
    if (!res.ok) {
        res.error_msg = "Server returned HTTP " + std::to_string(res.status_code) + ": " + res.response_body;
    }
    return res;
}

#endif // _WIN32

} // namespace brp0
