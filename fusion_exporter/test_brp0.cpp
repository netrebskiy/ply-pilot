#include "brp0_format.h"

#include <cassert>
#include <chrono>
#include <cmath>
#include <cstdio>
#include <cstring>
#include <string>
#include <thread>
#include <unordered_map>
#include <vector>

static bool near_d(double a, double b, double eps = 1e-6) {
    return std::fabs(a - b) <= eps;
}

static brp0::CachedBodyData make_sample_cached_plate() {
    brp0::CachedBodyData b;
    b.body_name = "TestPlate";
    b.revision_id = "rev1";

    // 100 x 60 x 10 mm plate in local [0..100, 0..60, 0..10]
    brp0::BRP0_Edge e0{};
    e0.curve_type = brp0::CURVE_LINE;
    e0.p0[0] = 0.0; e0.p0[1] = 0.0; e0.p0[2] = 10.0;
    e0.p1[0] = 100.0; e0.p1[1] = 0.0; e0.p1[2] = 10.0;

    brp0::BRP0_Edge e1{};
    e1.curve_type = brp0::CURVE_ARC;
    e1.p0[0] = 50.0; e1.p0[1] = 30.0; e1.p0[2] = 10.0;
    e1.p1[0] = 0.0; e1.p1[1] = 0.0; e1.p1[2] = 1.0;
    e1.p2[0] = 1.0; e1.p2[1] = 0.0; e1.p2[2] = 0.0;
    e1.radius = 10.0;
    e1.start_angle = 0.0;
    e1.end_angle = 3.14159265358979323846;

    brp0::BRP0_Edge e2{};
    e2.curve_type = brp0::CURVE_CIRCLE;
    e2.p0[0] = 50.0; e2.p0[1] = 30.0; e2.p0[2] = 10.0;
    e2.p1[0] = 0.0; e2.p1[1] = 0.0; e2.p1[2] = 1.0;
    e2.radius = 5.0;

    brp0::BRP0_Edge e3{};
    e3.curve_type = brp0::CURVE_NURBS;
    e3.nurbs_degree = 1;
    e3.nurbs_ctrl_start = 0;
    e3.nurbs_ctrl_count = 2;
    e3.nurbs_knot_start = 0;
    e3.nurbs_knot_count = 4;

    b.edges = {e0, e1, e2, e3};

    brp0::BRP0_Nurbs_Ctrl c0{{0.0, 60.0, 10.0}, 1.0};
    brp0::BRP0_Nurbs_Ctrl c1{{100.0, 60.0, 10.0}, 1.0};
    b.nurbs_ctrls = {c0, c1};
    b.nurbs_knots = {0.0, 0.0, 1.0, 1.0};

    b.coedges = {
        {0, 0, 0, 0},
        {1, 0, 0, 0},
        {2, 1, 1, 0},
        {3, 0, 0, 0},
    };
    b.loops = {
        {0, 0, 3, 1},
        {0, 2, 1, 0},
    };

    b.mesh_verts = {
        {{0.0f, 0.0f, 10.0f}, {0.0f, 0.0f, 1.0f}, 0, 0},
        {{100.0f, 0.0f, 10.0f}, {0.0f, 0.0f, 1.0f}, 0, 0},
        {{100.0f, 60.0f, 10.0f}, {0.0f, 0.0f, 1.0f}, 0, 0},
        {{0.0f, 60.0f, 10.0f}, {0.0f, 0.0f, 1.0f}, 0, 0},
    };
    b.mesh_indices = {0, 1, 2, 0, 2, 3};

    brp0::BRP0_Face f{};
    f.origin[2] = 10.0;
    f.normal[2] = 1.0;
    f.u_axis[0] = 1.0;
    f.v_axis[1] = 1.0;
    f.area = 6000.0;
    f.loop_start = 0;
    f.loop_count = 2;
    f.surface_type = brp0::SURFACE_PLANE;
    f.mesh_index_start = 0;
    f.mesh_index_count = 6;
    b.faces = {f};

    b.bbox_min[0] = 0.0; b.bbox_min[1] = 0.0; b.bbox_min[2] = 0.0;
    b.bbox_max[0] = 100.0; b.bbox_max[1] = 60.0; b.bbox_max[2] = 10.0;
    b.valid = true;
    return b;
}

static void test_serializer_and_instancing() {
    brp0::CachedBodyData plate = make_sample_cached_plate();
    brp0::BRP0Builder builder;

    // Body 0: identity transform
    const uint32_t b0 = brp0::emit_transformed_body(
        builder, plate, brp0::RigidTransform::identity(), "Plate_1", 0, 0, brp0::BRP0_BODY_FLAG_SOLID
    );
    assert(b0 == 0);

    // Body 1: +90 deg rotation around Z and translation (20, 30, 5) cm = (200, 300, 50) mm
    // x' = (0, 1, 0), y' = (-1, 0, 0), z' = (0, 0, 1)
    const double orig_cm[3] = {20.0, 30.0, 5.0};
    const double x_ax[3] = {0.0, 1.0, 0.0};
    const double y_ax[3] = {-1.0, 0.0, 0.0};
    const double z_ax[3] = {0.0, 0.0, 1.0};
    const brp0::RigidTransform xf = brp0::RigidTransform::from_cm_axes(orig_cm, x_ax, y_ax, z_ax);
    assert(xf.is_rigid_positive && !xf.is_identity);

    const uint32_t b1 = brp0::emit_transformed_body(
        builder, plate, xf, "Plate_2", 0, 1, brp0::BRP0_BODY_FLAG_SOLID
    );
    assert(b1 == 1);

    builder.add_component("tok:plate", "TestPlate", b0, 0, 0, 2, brp0::BRP0_COMP_FLAG_LEAF);
    builder.add_node(brp0::U32_MAX_VAL, 0, b0, "TestPlate:1", 0, brp0::BRP0_NODE_FLAG_LEAF);
    builder.add_node(brp0::U32_MAX_VAL, 0, b1, "TestPlate:2", 0, brp0::BRP0_NODE_FLAG_LEAF);

    const std::vector<uint8_t> raw = builder.serialize();
    assert(raw.size() >= sizeof(brp0::BRP0_Header));
    assert(raw.size() % 8 == 0);

    brp0::BRP0_Header hdr{};
    std::memcpy(&hdr, raw.data(), sizeof(hdr));
    assert(hdr.magic == brp0::BRP0_MAGIC);
    assert(hdr.version == brp0::BRP0_VERSION);
    assert(hdr.total_bytes == raw.size());
    assert(hdr.component_count == 1);
    assert(hdr.node_count == 2);
    assert(hdr.body_count == 2);
    assert(hdr.face_count == 2);
    assert(hdr.loop_count == 4);
    assert(hdr.coedge_count == 8);
    assert(hdr.edge_count == 8);
    assert(hdr.nurbs_ctrl_count == 4);
    assert(hdr.nurbs_knot_count == 8);
    assert(hdr.mesh_vert_count == 8);
    assert(hdr.mesh_index_count == 12);

    // Check transformed Face 1 (origin = (200, 300, 60), u_axis = (0,1,0), v_axis = (-1,0,0), normal = (0,0,1))
    const auto* faces = reinterpret_cast<const brp0::BRP0_Face*>(raw.data() + hdr.faces_offset);
    assert(faces[1].body_id == 1);
    assert(faces[1].loop_start == 2);
    assert(faces[1].mesh_index_start == 6);
    assert(near_d(faces[1].origin[0], 200.0) && near_d(faces[1].origin[1], 300.0) && near_d(faces[1].origin[2], 60.0));
    assert(near_d(faces[1].u_axis[0], 0.0) && near_d(faces[1].u_axis[1], 1.0) && near_d(faces[1].u_axis[2], 0.0));
    assert(near_d(faces[1].v_axis[0], -1.0) && near_d(faces[1].v_axis[1], 0.0) && near_d(faces[1].v_axis[2], 0.0));
    assert(near_d(faces[1].normal[0], 0.0) && near_d(faces[1].normal[1], 0.0) && near_d(faces[1].normal[2], 1.0));

    // Check transformed Edges 4..7 and NURBS ctrl rebase
    const auto* edges = reinterpret_cast<const brp0::BRP0_Edge*>(raw.data() + hdr.edges_offset);
    // Line (0,0,10)->(100,0,10) maps to (200,300,60)->(200,400,60)
    assert(near_d(edges[4].p0[0], 200.0) && near_d(edges[4].p0[1], 300.0) && near_d(edges[4].p0[2], 60.0));
    assert(near_d(edges[4].p1[0], 200.0) && near_d(edges[4].p1[1], 400.0) && near_d(edges[4].p1[2], 60.0));
    // Arc refVector (1,0,0) maps to (0,1,0); center (50,30,10) maps to (200-30, 300+50, 60) = (170, 350, 60)
    assert(near_d(edges[5].p0[0], 170.0) && near_d(edges[5].p0[1], 350.0) && near_d(edges[5].p0[2], 60.0));
    assert(near_d(edges[5].p2[0], 0.0) && near_d(edges[5].p2[1], 1.0) && near_d(edges[5].p2[2], 0.0));
    // NURBS indices rebased
    assert(edges[7].nurbs_ctrl_start == 2 && edges[7].nurbs_knot_start == 4);

    // Check transformed mesh vertex & index rebasing
    const auto* mverts = reinterpret_cast<const brp0::BRP0_Mesh_Vertex*>(raw.data() + hdr.mesh_verts_offset);
    const auto* midxs = reinterpret_cast<const uint32_t*>(raw.data() + hdr.mesh_idxs_offset);
    assert(mverts[5].body_id == 1 && mverts[5].face_id == 1);
    assert(near_d(mverts[5].pos[0], 200.0, 1e-4) && near_d(mverts[5].pos[1], 400.0, 1e-4) && near_d(mverts[5].pos[2], 60.0, 1e-4));
    assert(midxs[6] == 4 && midxs[7] == 5 && midxs[8] == 6);

    // Check Body 1 rotated bbox: local [0..100, 0..60, 10] -> world [140..200, 300..400, 60]
    const auto* bodies = reinterpret_cast<const brp0::BRP0_Body*>(raw.data() + hdr.bodies_offset);
    assert(near_d(bodies[1].bbox_min[0], 140.0, 1e-4) && near_d(bodies[1].bbox_min[1], 300.0, 1e-4));
    assert(near_d(bodies[1].bbox_max[0], 200.0, 1e-4) && near_d(bodies[1].bbox_max[1], 400.0, 1e-4));
}

#ifdef _WIN32
static void test_http_post_loopback() {
    std::string h, p, path;
    assert(brp0::parse_http_url("http://127.0.0.1:18490/api/design", h, p, path));
    assert(h == "127.0.0.1" && p == "18490" && path == "/api/design");

    brp0::CachedBodyData plate = make_sample_cached_plate();
    brp0::BRP0Builder builder;
    brp0::emit_transformed_body(builder, plate, brp0::RigidTransform::identity(), "LoopPlate", 0, 0, brp0::BRP0_BODY_FLAG_SOLID);
    builder.add_component("tok:loop", "LoopPlate", 0, 0, 0, 1, brp0::BRP0_COMP_FLAG_LEAF);
    builder.add_node(brp0::U32_MAX_VAL, 0, 0, "LoopPlate:1", 0, brp0::BRP0_NODE_FLAG_LEAF);
    const std::vector<uint8_t> payload = builder.serialize();

    WSADATA wsa{};
    assert(WSAStartup(MAKEWORD(2, 2), &wsa) == 0);

    SOCKET listen_sock = socket(AF_INET, SOCK_STREAM, IPPROTO_TCP);
    assert(listen_sock != INVALID_SOCKET);

    sockaddr_in addr{};
    addr.sin_family = AF_INET;
    addr.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
    addr.sin_port = 0; // ephemeral port
    assert(bind(listen_sock, reinterpret_cast<const sockaddr*>(&addr), sizeof(addr)) == 0);
    assert(listen(listen_sock, 1) == 0);

    sockaddr_in bound{};
    int blen = sizeof(bound);
    assert(getsockname(listen_sock, reinterpret_cast<sockaddr*>(&bound), &blen) == 0);
    const unsigned short port = ntohs(bound.sin_port);

    std::string rx_header;
    std::vector<uint8_t> rx_body;
    std::thread server_thread([&]() {
        SOCKET client = accept(listen_sock, nullptr, nullptr);
        if (client == INVALID_SOCKET) return;
        std::string buf;
        char tmp[4096];
        size_t hdr_end = std::string::npos;
        while (hdr_end == std::string::npos) {
            const int n = recv(client, tmp, sizeof(tmp), 0);
            if (n <= 0) break;
            buf.append(tmp, static_cast<size_t>(n));
            hdr_end = buf.find("\r\n\r\n");
        }
        if (hdr_end != std::string::npos) {
            rx_header = buf.substr(0, hdr_end);
            rx_body.assign(buf.begin() + static_cast<std::ptrdiff_t>(hdr_end + 4), buf.end());
            while (rx_body.size() < payload.size()) {
                const int n = recv(client, tmp, sizeof(tmp), 0);
                if (n <= 0) break;
                rx_body.insert(rx_body.end(), reinterpret_cast<uint8_t*>(tmp), reinterpret_cast<uint8_t*>(tmp) + n);
            }
            const char* resp =
                "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: 15\r\nConnection: close\r\n\r\n{\"status\":\"ok\"}";
            send(client, resp, static_cast<int>(std::strlen(resp)), 0);
        }
        closesocket(client);
    });

    const std::string url = "http://127.0.0.1:" + std::to_string(port) + "/api/design";
    const brp0::HttpPostResult res = brp0::http_post_brp0_win32(
        payload.data(), payload.size(), url, "CppTestDesign", 5000
    );
    server_thread.join();
    closesocket(listen_sock);
    WSACleanup();

    assert(res.ok);
    assert(res.status_code == 200);
    assert(res.response_body == "{\"status\":\"ok\"}");
    assert(rx_header.find("X-Design-Name: CppTestDesign") != std::string::npos);
    assert(rx_body == payload);
}
#endif

static void test_mirrored_rigid_transform() {
    brp0::CachedBodyData plate = make_sample_cached_plate();

    // Reflection across YZ plane (x -> -x) + translation (10, 0, 0) cm = (100, 0, 0) mm
    const double mat_row_major[16] = {
        -1.0, 0.0, 0.0, 10.0,
         0.0, 1.0, 0.0,  0.0,
         0.0, 0.0, 1.0,  0.0,
         0.0, 0.0, 0.0,  1.0,
    };
    const brp0::RigidTransform mxf = brp0::RigidTransform::from_matrix4x4_cm(mat_row_major, true);
    assert(mxf.is_rigid && mxf.is_mirrored && !mxf.is_rigid_positive && !mxf.is_identity);

    // Also verify col-major produces identical RigidTransform
    const double mat_col_major[16] = {
        -1.0, 0.0, 0.0, 0.0,
         0.0, 1.0, 0.0, 0.0,
         0.0, 0.0, 1.0, 0.0,
        10.0, 0.0, 0.0, 1.0,
    };
    const brp0::RigidTransform mxf_col = brp0::RigidTransform::from_matrix4x4_cm(mat_col_major, false);
    assert(mxf_col.is_rigid && mxf_col.is_mirrored);
    assert(near_d(mxf_col.origin_mm[0], 100.0) && near_d(mxf_col.x_axis[0], -1.0));

    brp0::BRP0Builder builder;
    const uint32_t bid = brp0::emit_transformed_body(
        builder, plate, mxf, "MirroredPlate", 0, 0, brp0::BRP0_BODY_FLAG_SOLID
    );
    assert(bid == 0);
    const std::vector<uint8_t> raw = builder.serialize();
    brp0::BRP0_Header hdr{};
    std::memcpy(&hdr, raw.data(), sizeof(hdr));

    const auto* faces = reinterpret_cast<const brp0::BRP0_Face*>(raw.data() + hdr.faces_offset);
    const auto* coedges = reinterpret_cast<const brp0::BRP0_CoEdge*>(raw.data() + hdr.coedges_offset);
    const auto* edges = reinterpret_cast<const brp0::BRP0_Edge*>(raw.data() + hdr.edges_offset);
    const auto* midxs = reinterpret_cast<const uint32_t*>(raw.data() + hdr.mesh_idxs_offset);

    // Outward normal (0,0,1) preserved; u_axis (-1,0,0); v_axis flipped to (0,-1,0) so (u,v,n) is right-handed!
    assert(near_d(faces[0].normal[2], 1.0));
    assert(near_d(faces[0].u_axis[0], -1.0));
    assert(near_d(faces[0].v_axis[1], -1.0));

    // Arc (edge 1) & Circle (edge 2) normals must be negated: (0, 0, -1)
    assert(near_d(edges[1].p0[0], 50.0) && near_d(edges[1].p0[1], 30.0));
    assert(near_d(edges[1].p1[2], -1.0)); // negated arc normal
    assert(near_d(edges[1].p2[0], -1.0)); // reflected ref_vec
    assert(near_d(edges[2].p1[2], -1.0)); // negated circle normal

    // Loop 0 had 3 coedges (edge_ids 0, 1, 2 with opposed 0, 0, 1) -> reversed to (2, 1, 0) with opposed flipped (0, 1, 1)
    assert(coedges[0].edge_id == 2 && coedges[0].is_opposed_to_edge == 0);
    assert(coedges[1].edge_id == 1 && coedges[1].is_opposed_to_edge == 1);
    assert(coedges[2].edge_id == 0 && coedges[2].is_opposed_to_edge == 1);

    // Mesh triangles swapped (0,1,2) -> (0,2,1) and (0,2,3) -> (0,3,2)
    assert(midxs[0] == 0 && midxs[1] == 2 && midxs[2] == 1);
    assert(midxs[3] == 0 && midxs[4] == 3 && midxs[5] == 2);
}

static void test_area_calculators() {
    constexpr double PI_VAL = 3.14159265358979323846;

    // 100 x 60 rectangle with radius-10 circular hole: exact area = 6000 - pi*100
    brp0::CachedBodyData b;
    auto add_line = [&](double x0, double y0, double x1, double y1) -> uint32_t {
        brp0::BRP0_Edge e{};
        e.curve_type = brp0::CURVE_LINE;
        e.p0[0] = x0; e.p0[1] = y0; e.p0[2] = 0.0;
        e.p1[0] = x1; e.p1[1] = y1; e.p1[2] = 0.0;
        b.edges.push_back(e);
        return static_cast<uint32_t>(b.edges.size() - 1);
    };
    const uint32_t l0 = add_line(0, 0, 100, 0);
    const uint32_t l1 = add_line(100, 0, 100, 60);
    const uint32_t l2 = add_line(100, 60, 0, 60);
    const uint32_t l3 = add_line(0, 60, 0, 0);
    brp0::BRP0_Edge hole{};
    hole.curve_type = brp0::CURVE_CIRCLE;
    hole.p0[0] = 50.0; hole.p0[1] = 30.0; hole.p0[2] = 0.0;
    hole.p1[2] = 1.0;
    hole.radius = 10.0;
    b.edges.push_back(hole);
    const uint32_t lc = static_cast<uint32_t>(b.edges.size() - 1);

    b.coedges = {
        {l0, 0, 0, 0},
        {l1, 0, 0, 0},
        {l2, 0, 0, 0},
        {l3, 0, 0, 0},
        {lc, 1, 1, 0}, // CW hole
    };
    b.loops = {
        {0, 0, 4, 1},
        {0, 4, 1, 0},
    };
    brp0::BRP0_Face f{};
    f.normal[2] = 1.0;
    f.u_axis[0] = 1.0;
    f.v_axis[1] = 1.0;
    f.surface_type = brp0::SURFACE_PLANE;
    const double area_rect_hole = brp0::compute_planar_face_area_mm2(b, f, 0, 2);
    assert(near_d(area_rect_hole, 6000.0 - PI_VAL * 100.0, 1e-6));

    // Semicircle (radius 20) + closing diameter line: exact area = 0.5 * pi * 400
    brp0::CachedBodyData semi;
    brp0::BRP0_Edge arc{};
    arc.curve_type = brp0::CURVE_ARC;
    arc.p0[0] = 0.0; arc.p0[1] = 0.0; arc.p0[2] = 0.0;
    arc.p1[2] = 1.0;
    arc.p2[0] = 1.0;
    arc.radius = 20.0;
    arc.start_angle = 0.0;
    arc.end_angle = PI_VAL;
    semi.edges.push_back(arc);
    brp0::BRP0_Edge chord{};
    chord.curve_type = brp0::CURVE_LINE;
    chord.p0[0] = -20.0; chord.p1[0] = 20.0;
    semi.edges.push_back(chord);
    semi.coedges = {{0, 0, 0, 0}, {1, 0, 0, 0}};
    semi.loops = {{0, 0, 2, 1}};
    const double area_semi = brp0::compute_planar_face_area_mm2(semi, f, 0, 1);
    assert(near_d(area_semi, 0.5 * PI_VAL * 400.0, 1e-6));

    // Mesh triangle area (100 x 60 quad = 6000)
    brp0::CachedBodyData plate = make_sample_cached_plate();
    const double area_mesh = brp0::compute_mesh_area_mm2(
        plate.mesh_verts.data(), plate.mesh_verts.size(),
        plate.mesh_indices.data(), plate.mesh_indices.size()
    );
    assert(near_d(area_mesh, 6000.0, 1e-4));
}

struct PlanarFaceFixture {
    brp0::CachedBodyData b;
    double o[3], ex[3], ey[3], n[3];
    uint32_t face_loop_start = 0;

    PlanarFaceFixture(const double origin[3], const double x_axis[3], const double y_axis[3]) {
        for (int i = 0; i < 3; ++i) {
            o[i] = origin[i];
            ex[i] = x_axis[i];
            ey[i] = y_axis[i];
        }
        n[0] = ex[1] * ey[2] - ex[2] * ey[1];
        n[1] = ex[2] * ey[0] - ex[0] * ey[2];
        n[2] = ex[0] * ey[1] - ex[1] * ey[0];
    }
    void map(double x, double y, double out[3]) const {
        for (int i = 0; i < 3; ++i) out[i] = o[i] + x * ex[i] + y * ey[i];
    }
    void coedge(const brp0::BRP0_Edge& e, bool opposed) {
        b.edges.push_back(e);
        b.coedges.push_back({static_cast<uint32_t>(b.edges.size() - 1), static_cast<uint32_t>(b.loops.size()), opposed ? 1u : 0u, 0u});
    }
    void line(double x0, double y0, double x1, double y1) {
        brp0::BRP0_Edge e{};
        e.curve_type = brp0::CURVE_LINE;
        map(x0, y0, e.p0);
        map(x1, y1, e.p1);
        coedge(e, false);
    }
    // CCW arc about the plane normal from a0 to a1 (a1 > a0); opposed walks it from a1 back to a0
    void arc(double cx, double cy, double r, double a0, double a1, bool opposed) {
        brp0::BRP0_Edge e{};
        e.curve_type = brp0::CURVE_ARC;
        map(cx, cy, e.p0);
        for (int i = 0; i < 3; ++i) {
            e.p1[i] = n[i];
            e.p2[i] = ex[i];
        }
        e.radius = r;
        e.start_angle = a0;
        e.end_angle = a1;
        coedge(e, opposed);
    }
    void circle(double cx, double cy, double r, bool flip_normal) {
        brp0::BRP0_Edge e{};
        e.curve_type = brp0::CURVE_CIRCLE;
        map(cx, cy, e.p0);
        for (int i = 0; i < 3; ++i) e.p1[i] = flip_normal ? -n[i] : n[i];
        e.radius = r;
        coedge(e, false);
    }
    void nurbs2(double x0, double y0, double x1, double y1, double x2, double y2) {
        brp0::BRP0_Edge e{};
        e.curve_type = brp0::CURVE_NURBS;
        e.nurbs_degree = 2;
        e.nurbs_ctrl_start = static_cast<uint32_t>(b.nurbs_ctrls.size());
        e.nurbs_ctrl_count = 3;
        e.nurbs_knot_start = static_cast<uint32_t>(b.nurbs_knots.size());
        e.nurbs_knot_count = 6;
        brp0::BRP0_Nurbs_Ctrl c[3]{};
        map(x0, y0, c[0].pos);
        map(x1, y1, c[1].pos);
        map(x2, y2, c[2].pos);
        for (auto& cc : c) {
            cc.weight = 1.0;
            b.nurbs_ctrls.push_back(cc);
        }
        b.nurbs_knots.insert(b.nurbs_knots.end(), {0.0, 0.0, 0.0, 1.0, 1.0, 1.0});
        coedge(e, false);
    }
    void end_loop(bool outer, uint32_t coedge_start) {
        b.loops.push_back({0u, coedge_start, static_cast<uint32_t>(b.coedges.size()) - coedge_start, outer ? 1u : 0u});
    }
    uint32_t ce() const { return static_cast<uint32_t>(b.coedges.size()); }
    brp0::BRP0_Face face() const {
        brp0::BRP0_Face f{};
        for (int i = 0; i < 3; ++i) {
            f.origin[i] = o[i];
            f.normal[i] = n[i];
            f.u_axis[i] = ex[i];
            f.v_axis[i] = ey[i];
        }
        f.surface_type = brp0::SURFACE_PLANE;
        f.loop_start = 0;
        f.loop_count = static_cast<uint32_t>(b.loops.size());
        return f;
    }
};

struct HoleCircle { double x, y, r; };

static void check_planar_triangulation(PlanarFaceFixture& fx, const std::vector<HoleCircle>& holes) {
    const brp0::BRP0_Face f = fx.face();
    const double exact = brp0::compute_planar_face_area_mm2(fx.b, f, 0, f.loop_count);
    assert(brp0::triangulate_planar_face(fx.b, f, 7u, 0, f.loop_count));
    const auto& mv = fx.b.mesh_verts;
    const auto& mi = fx.b.mesh_indices;
    assert(!mi.empty() && mi.size() % 3 == 0);
    for (const auto& v : mv) {
        assert(v.face_id == 7u);
        const double d = (v.pos[0] - fx.o[0]) * fx.n[0] + (v.pos[1] - fx.o[1]) * fx.n[1] + (v.pos[2] - fx.o[2]) * fx.n[2];
        assert(std::fabs(d) < 1e-3);
        assert(near_d(v.normal[0], fx.n[0], 1e-6) && near_d(v.normal[1], fx.n[1], 1e-6) && near_d(v.normal[2], fx.n[2], 1e-6));
    }
    double area = 0.0;
    for (size_t t = 0; t < mi.size(); t += 3) {
        assert(mi[t] < mv.size() && mi[t + 1] < mv.size() && mi[t + 2] < mv.size());
        const float* a = mv[mi[t]].pos;
        const float* b = mv[mi[t + 1]].pos;
        const float* c = mv[mi[t + 2]].pos;
        const double ab[3] = {double(b[0]) - a[0], double(b[1]) - a[1], double(b[2]) - a[2]};
        const double ac[3] = {double(c[0]) - a[0], double(c[1]) - a[1], double(c[2]) - a[2]};
        const double cr[3] = {ab[1] * ac[2] - ab[2] * ac[1], ab[2] * ac[0] - ab[0] * ac[2], ab[0] * ac[1] - ab[1] * ac[0]};
        const double along_n = cr[0] * fx.n[0] + cr[1] * fx.n[1] + cr[2] * fx.n[2];
        assert(along_n > -1e-6); // CCW about the face normal
        area += 0.5 * along_n;
        // No triangle may sit inside a hole
        double cen[3] = {(double(a[0]) + b[0] + c[0]) / 3.0, (double(a[1]) + b[1] + c[1]) / 3.0, (double(a[2]) + b[2] + c[2]) / 3.0};
        const double lx = (cen[0] - fx.o[0]) * fx.ex[0] + (cen[1] - fx.o[1]) * fx.ex[1] + (cen[2] - fx.o[2]) * fx.ex[2];
        const double ly = (cen[0] - fx.o[0]) * fx.ey[0] + (cen[1] - fx.o[1]) * fx.ey[1] + (cen[2] - fx.o[2]) * fx.ey[2];
        for (const HoleCircle& h : holes) {
            assert(std::hypot(lx - h.x, ly - h.y) > h.r - 0.06);
        }
    }
    // Chordal sampling within PLANAR_MESH_CHORD_TOL_MM keeps the mesh area within 0.3% of the exact area
    assert(std::fabs(area - exact) <= 3e-3 * exact);
}

static void test_planar_triangulation() {
    constexpr double PI_VAL = 3.14159265358979323846;

    // 1. Rectangle with one circular hole (hole circle normal opposite the face)
    {
        const double o[3] = {0.0, 0.0, 10.0}, ex[3] = {1.0, 0.0, 0.0}, ey[3] = {0.0, 1.0, 0.0};
        PlanarFaceFixture fx(o, ex, ey);
        uint32_t s = fx.ce();
        fx.line(0, 0, 100, 0); fx.line(100, 0, 100, 60); fx.line(100, 60, 0, 60); fx.line(0, 60, 0, 0);
        fx.end_loop(true, s);
        s = fx.ce();
        fx.circle(50, 30, 10, true);
        fx.end_loop(false, s);
        check_planar_triangulation(fx, {{50, 30, 10}});
    }

    // 2. Tilted plate (normal +X) with a 5x2 grid of holes, a slot and a rectangular cutout
    {
        const double o[3] = {5.0, -20.0, 3.0}, ex[3] = {0.0, 1.0, 0.0}, ey[3] = {0.0, 0.0, 1.0};
        PlanarFaceFixture fx(o, ex, ey);
        std::vector<HoleCircle> holes;
        uint32_t s = fx.ce();
        fx.line(0, 0, 200, 0); fx.line(200, 0, 200, 100); fx.line(200, 100, 0, 100); fx.line(0, 100, 0, 0);
        fx.end_loop(true, s);
        for (int gx = 0; gx < 5; ++gx) {
            for (int gy = 0; gy < 2; ++gy) {
                const double cx = 20.0 + gx * 30.0, cy = 20.0 + gy * 60.0;
                s = fx.ce();
                fx.circle(cx, cy, 6.0, true);
                fx.end_loop(false, s);
                holes.push_back({cx, cy, 6.0});
            }
        }
        // Holes run clockwise, as Fusion reports them. Slot: two lines + two opposed semicircle ends
        s = fx.ce();
        fx.arc(50, 45, 10, PI_VAL, 2.0 * PI_VAL, true);
        fx.line(40, 45, 40, 55);
        fx.arc(50, 55, 10, 0.0, PI_VAL, true);
        fx.line(60, 55, 60, 45);
        fx.end_loop(false, s);
        s = fx.ce();
        fx.line(170, 40, 170, 60); fx.line(170, 60, 190, 60); fx.line(190, 60, 190, 40); fx.line(190, 40, 170, 40);
        fx.end_loop(false, s);
        check_planar_triangulation(fx, holes);
    }

    // 3. Concave U-shape: spline bottom edge, opposed arc at the bottom of the notch
    {
        const double o[3] = {0.0, 0.0, 0.0}, ex[3] = {1.0, 0.0, 0.0}, ey[3] = {0.0, 1.0, 0.0};
        PlanarFaceFixture fx(o, ex, ey);
        uint32_t s = fx.ce();
        fx.nurbs2(0, 0, 50, -10, 100, 0);
        fx.line(100, 0, 100, 80);
        fx.line(100, 80, 70, 80);
        fx.line(70, 80, 70, 40);
        fx.arc(50, 40, 20, PI_VAL, 2.0 * PI_VAL, true);
        fx.line(30, 40, 30, 80);
        fx.line(30, 80, 0, 80);
        fx.line(0, 80, 0, 0);
        fx.end_loop(true, s);
        s = fx.ce();
        fx.circle(85, 15, 5, true);
        fx.end_loop(false, s);
        check_planar_triangulation(fx, {{85, 15, 5}, {50, 60, 20}});
    }

    // 4. Degenerate loop and missing outer loop fail without touching the mesh
    {
        const double o[3] = {0.0, 0.0, 0.0}, ex[3] = {1.0, 0.0, 0.0}, ey[3] = {0.0, 1.0, 0.0};
        PlanarFaceFixture fx(o, ex, ey);
        uint32_t s = fx.ce();
        fx.line(0, 0, 10, 0); fx.line(10, 0, 20, 0); fx.line(20, 0, 0, 0);
        fx.end_loop(true, s);
        const brp0::BRP0_Face f = fx.face();
        assert(!brp0::triangulate_planar_face(fx.b, f, 0u, 0, f.loop_count));
        assert(fx.b.mesh_verts.empty() && fx.b.mesh_indices.empty());

        PlanarFaceFixture fy(o, ex, ey);
        s = fy.ce();
        fy.circle(0, 0, 5, false);
        fy.end_loop(false, s);
        const brp0::BRP0_Face g = fy.face();
        assert(!brp0::triangulate_planar_face(fy.b, g, 0u, 0, g.loop_count));
        assert(fy.b.mesh_verts.empty() && fy.b.mesh_indices.empty());
    }

    std::printf("[C++ Test] Planar face triangulation (holes, slots, tilted plane, splines, concave arcs) PASSED.\n");
}

static void test_disk_cache_roundtrip() {
    std::unordered_map<std::string, brp0::CachedComponentData> cache;
    brp0::CachedComponentData c;
    c.comp_revision_id = "comp_rev_42";
    c.is_sheet_metal = true;
    c.display_rev_id = "disp_rev_1";
    c.flat_rev_id = "flat_rev_1";
    c.score_rev_ids = {"score_rev_1"};
    c.display_body = make_sample_cached_plate();
    c.flat_body = make_sample_cached_plate();
    c.score_bodies = {make_sample_cached_plate()};
    cache.emplace("tok:panel_01", std::move(c));

    const std::vector<uint8_t> blob = brp0::serialize_component_cache(cache);
    assert(!blob.empty());

    std::unordered_map<std::string, brp0::CachedComponentData> loaded;
    assert(brp0::deserialize_component_cache(blob.data(), blob.size(), loaded));
    assert(loaded.size() == 1);
    auto it = loaded.find("tok:panel_01");
    assert(it != loaded.end());
    assert(it->second.comp_revision_id == "comp_rev_42");
    assert(it->second.is_sheet_metal);
    assert(it->second.display_body.valid);
    assert(it->second.display_body.faces.size() == 1);
    assert(it->second.display_body.edges.size() == 4);
    assert(it->second.display_body.mesh_verts.size() == 4);
    assert(it->second.score_bodies.size() == 1);

    // Truncated/corrupt buffer must fail safely
    std::unordered_map<std::string, brp0::CachedComponentData> bad;
    assert(!brp0::deserialize_component_cache(blob.data(), blob.size() / 2, bad));
}

static void test_parallel_direct_serializer_and_benchmark() {
    // 1) Byte-for-byte parity between serial BRP0Builder and parallel direct serializer
    brp0::CachedBodyData plate = make_sample_cached_plate();
    const double orig_cm[3] = {20.0, 30.0, 5.0};
    const double x_ax[3] = {0.0, 1.0, 0.0};
    const double y_ax[3] = {-1.0, 0.0, 0.0};
    const double z_ax[3] = {0.0, 0.0, 1.0};
    const brp0::RigidTransform rot_xf = brp0::RigidTransform::from_cm_axes(orig_cm, x_ax, y_ax, z_ax);
    const double mirror_m[16] = {
        -1, 0, 0, 50,
         0, 1, 0, 10,
         0, 0, 1,  0,
         0, 0, 0,  1,
    };
    const brp0::RigidTransform mir_xf = brp0::RigidTransform::from_matrix4x4_cm(mirror_m, true);

    brp0::BRP0Builder serial_b;
    std::vector<brp0::ParallelBodyJob> jobs;
    std::vector<brp0::ParallelNodeDesc> nodes;
    constexpr size_t N_TEST = 64;
    for (size_t i = 0; i < N_TEST; ++i) {
        const brp0::RigidTransform& xf = (i % 3 == 0) ? brp0::RigidTransform::identity()
                                       : ((i % 3 == 1) ? rot_xf : mir_xf);
        const std::string bname = "Body_" + std::to_string(i);
        const uint32_t bid = brp0::emit_transformed_body(
            serial_b, plate, xf, bname, 0, static_cast<uint32_t>(i), brp0::BRP0_BODY_FLAG_SOLID
        );
        jobs.push_back(brp0::ParallelBodyJob{&plate, xf, bname, 0, static_cast<uint32_t>(i), brp0::BRP0_BODY_FLAG_SOLID});
        nodes.push_back(brp0::ParallelNodeDesc{brp0::U32_MAX_VAL, 0, bid, "Node_" + std::to_string(i), 0, brp0::BRP0_NODE_FLAG_LEAF});
    }
    serial_b.add_component("tok:p", "Plate", 0, 0, 0, static_cast<uint32_t>(N_TEST), brp0::BRP0_COMP_FLAG_LEAF);
    for (const auto& nd : nodes) {
        serial_b.add_node(nd.parent_node, nd.component_idx, nd.display_body_id, nd.name, nd.depth, nd.flags);
    }
    std::vector<brp0::ParallelComponentDesc> comps = {
        {"tok:p", "Plate", 0, 0, 0, static_cast<uint32_t>(N_TEST), brp0::BRP0_COMP_FLAG_LEAF}
    };

    const std::vector<uint8_t> raw_serial = serial_b.serialize();
    brp0::ParallelPool pool;
    const std::vector<uint8_t> raw_parallel = brp0::serialize_jobs_parallel(jobs, comps, nodes, &pool);
    assert(raw_serial.size() == raw_parallel.size());
    assert(std::memcmp(raw_serial.data(), raw_parallel.data(), raw_serial.size()) == 0);

    // 2) Benchmark 1,518 bodies (~24 MB payload, matching 'atakebune' assembly scale)
    brp0::CachedBodyData heavy = make_sample_cached_plate();
    heavy.faces.resize(16, heavy.faces[0]);
    heavy.edges.resize(46, heavy.edges[0]);
    heavy.loops.resize(20, heavy.loops[0]);
    heavy.coedges.resize(92, heavy.coedges[0]);
    heavy.mesh_verts.resize(240, heavy.mesh_verts[0]);
    heavy.mesh_indices.resize(480, 0);

    std::vector<brp0::ParallelBodyJob> bench_jobs;
    std::vector<brp0::ParallelNodeDesc> bench_nodes;
    constexpr size_t N_BENCH = 1518;
    bench_jobs.reserve(N_BENCH);
    bench_nodes.reserve(N_BENCH);
    for (size_t i = 0; i < N_BENCH; ++i) {
        bench_jobs.push_back(brp0::ParallelBodyJob{
            &heavy, rot_xf, "PanelBody", static_cast<uint32_t>(i % 162), static_cast<uint32_t>(i), brp0::BRP0_BODY_FLAG_SOLID
        });
        bench_nodes.push_back(brp0::ParallelNodeDesc{
            brp0::U32_MAX_VAL, static_cast<uint32_t>(i % 162), static_cast<uint32_t>(i), "Panel:1", 0, brp0::BRP0_NODE_FLAG_LEAF
        });
    }
    std::vector<brp0::ParallelComponentDesc> bench_comps(162);
    for (size_t ci = 0; ci < 162; ++ci) {
        bench_comps[ci] = {"tok:" + std::to_string(ci), "Comp_" + std::to_string(ci), static_cast<uint32_t>(ci), 0, 0, 9, brp0::BRP0_COMP_FLAG_LEAF};
    }

    const auto t0 = std::chrono::steady_clock::now();
    const std::vector<uint8_t> bench_raw = brp0::serialize_jobs_parallel(bench_jobs, bench_comps, bench_nodes, &pool);
    const auto t1 = std::chrono::steady_clock::now();
    const double ms = std::chrono::duration<double, std::milli>(t1 - t0).count();
    assert(bench_raw.size() > 20 * 1024 * 1024);
    std::printf(
        "  [bench] 1518 bodies (%zu bytes) parallel direct serialize in %.2f ms (%zu threads)\n",
        bench_raw.size(), ms, pool.thread_count()
    );
    pool.shutdown();
}

int main() {
    test_serializer_and_instancing();
    test_mirrored_rigid_transform();
    test_area_calculators();
    test_planar_triangulation();
    test_disk_cache_roundtrip();
    test_parallel_direct_serializer_and_benchmark();
#ifdef _WIN32
    test_http_post_loopback();
#endif
    std::printf("BRP0 C++17 serializer, instancing, parallel emitter & Win32 HTTP POST self-test OK\n");
    return 0;
}
