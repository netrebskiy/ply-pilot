#include "brp0_format.h"
#include "hierarchy_select.h"
#include "make_flat.h"
#include "export_layout.h"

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

    b.coedges[0].is_opposed_to_edge = 1;
    b.coedges[2].is_opposed_to_edge = 1;
    b.coedges[4].is_opposed_to_edge = 0;
    f.origin[1] = 17;
    assert(near_d(brp0::compute_planar_face_area_mm2(b, f, 0, 2), area_rect_hole, 1e-6));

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

    semi.coedges[0].is_opposed_to_edge = 1;
    assert(near_d(brp0::compute_planar_face_area_mm2(semi, f, 0, 1), area_semi, 1e-6));

    // Mesh triangle area (100 x 60 quad = 6000)
    brp0::CachedBodyData plate = make_sample_cached_plate();
    const double area_mesh = brp0::compute_mesh_area_mm2(
        plate.mesh_verts.data(), plate.mesh_verts.size(),
        plate.mesh_indices.data(), plate.mesh_indices.size()
    );
    assert(near_d(area_mesh, 6000.0, 1e-4));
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
    c.display_body.radii.push_back({30.687365, 0, 0});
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
    assert(it->second.display_body.radii.size() == 1);
    assert(it->second.display_body.radii[0].mm == 30.687365);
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

    // Optional BND1 records must leave all v2 sections at their old offsets.
    std::vector<brp0::BendRecord> bends(2);
    bends[0].kind = brp0::BEND_DOWN;
    bends[0].value = 1.25;
    bends[0].b[0] = 140;
    bends[1].kind = brp0::EXTENT;
    bends[1].a[1] = bends[1].b[1] = 5;
    bends[1].b[0] = 140;
    auto sheet = comps;
    sheet[0].flags |= brp0::BRP0_COMP_FLAG_SHEET_METAL;
    const auto extended = brp0::serialize_jobs_parallel(jobs, sheet, nodes, &pool, bends);
    const auto& header = *reinterpret_cast<const brp0::BRP0_Header*>(extended.data());
    assert(header.version == 2 && header.flags == brp0::HAS_BENDS && header.total_bytes == extended.size());
    const auto offset = brp0::align_up_8(header.strings_offset + header.strings_bytes);
    assert(offset == raw_parallel.size() && offset + 8 + bends.size()*88 == extended.size());
    const auto* tag = reinterpret_cast<const uint32_t*>(extended.data() + offset);
    assert(tag[0] == 0x31444e42 && tag[1] == 2);
    assert(std::memcmp(tag+2, bends.data(), bends.size()*88) == 0);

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

static void test_hierarchy_selection() {
    // A face and edge on one body, a sibling body, and a separate assembly.
    enum { None, Face, Edge, Body, Sibling, Part, Assembly, Other };
    const int parents[] = {None, Body, Body, Part, Part, Assembly, None, None};
    hierarchy::History<int> history;
    std::vector<int> selection;
    int hit = None;
    int picks = 0;
    bool accept = true;
    auto step = [&](bool up) {
        return history.step(up, selection, [&](int entity) { return parents[entity]; },
            [&]() { ++picks; return hit; },
            [&](const std::vector<int>& next) {
                if (accept) selection = next;
                return accept;
            });
    };
    assert(!step(false) && picks == 0);
    assert(!step(true) && selection.empty());
    hit = Face;
    assert(step(true) && selection == std::vector<int>{Body});
    hit = Other;
    assert(step(true) && selection == std::vector<int>{Part});
    assert(step(true) && selection == std::vector<int>{Assembly});
    assert(!step(true) && picks == 2);
    accept = false;
    assert(!step(false) && selection.front() == Assembly);
    accept = true;
    assert(step(false) && selection.front() == Part);
    assert(step(false) && selection.front() == Body);
    assert(step(false) && selection.front() == Face);
    assert(!step(false));

    selection = {Face, Edge};
    assert(step(true) && selection == std::vector<int>{Body});
    assert(step(false) && selection == std::vector<int>({Face, Edge}));
    selection = {Face, Sibling};
    assert(step(true) && selection == std::vector<int>{Part});
    assert(step(false) && selection == std::vector<int>({Face, Sibling}));
    selection = {Body, Other};
    assert(!step(true) && selection == std::vector<int>({Body, Other}));
    selection = {Body};
    accept = false;
    assert(!step(true) && !step(false));
    accept = true;
    assert(step(true));
    selection = {Sibling}; // Manual selection supersedes this hold's history.
    assert(!step(false) && selection.front() == Sibling && picks == 2);
}

static void test_make_flat() {
    // 12 mm between skins, 9 mm from a recessed face to the same back.
    assert(near_d(plywood::inward_depth(1.2, -0.6), 1.2));
    assert(near_d(plywood::inward_depth(1.2, -0.3), 0.9));
    using Role = plywood::PlaneRole;
    using plywood::plane_role;
    assert(plane_role(1, 0, 1.2) == Role::Front);
    assert(plane_role(-1, 1.2, 1.2) == Role::Back);
    assert(plane_role(-1, 0.4, 1.2) == Role::Project);
    assert(plane_role(1, 0.8, 1.2) == Role::Project);
    assert(plane_role(0, 0.6, 1.2) == Role::StraightWall);
    assert(plane_role(1e-14, 0.2, 1.2) == Role::StraightWall);
    // Both sides of an oblique notch sweep area regardless of orientation.
    for (double sign : {-1., 1.}) {
        assert(plane_role(sign * 0.6, 0.6, 1.2) == Role::Project);
        assert(plane_role(sign * 0.999, 1.2, 1.2) == Role::Project);
        assert(plywood::straight_bore(sign));
        assert(!plywood::straight_bore(sign * 0.8));
    }
    assert(!plywood::valid_depth(0.02) && !plywood::valid_depth(-1));
    assert(!plywood::valid_depth(std::numeric_limits<double>::infinity()));
    // A 40 cm² overlap extruded to a user-edited 6 mm.
    assert(plywood::matches_plate(0.6, 0.6, -0.3, 40, 24));
    assert(!plywood::matches_plate(0.6, 0.6, 0.3, 40, 24));
    assert(!plywood::matches_plate(0.6, 1.2, -0.3, 40, 24));
    assert(!plywood::matches_plate(0.6, 0.6, -0.3, 40, 30));
}

static void test_visual_history() {
    hierarchy::VisualHistory<int> views, second;
    int visible = 15; // A, B, C and D.
    auto apply = [&](int from, int to) { assert(from == visible); visible = to; return true; };
    views.record(visible);
    second.record(7);
    views.record(visible = 10); // Hide A and C together.
    views.scroll(-1, apply);
    assert(visible == 15);
    views.record(visible);
    views.scroll(1, apply);
    assert(visible == 10);
    views.scroll(-1, [](int, int) { return false; });
    assert(views.cursor == 1);
    views.scroll(-1, apply);
    views.record(visible = 12);
    views.scroll(1, apply);
    assert(visible == 12 && views.states.size() == 2);
    for (int i = 1; i <= 60; ++i) views.record(visible = i);
    views.scroll(-100, apply);
    assert(visible == 10 && views.states.size() == 51);
    views.scroll(50, apply);
    assert(visible == 60 && second.states.size() == 1 && second.states.front() == 7);
}

static void test_proximity() {
    hierarchy::Bounds origin{{-3, -4, 0}, {3, 4, 0}};
    assert(origin.initial_radius() == 10);
    const hierarchy::Bounds other{{9, 6, -1}, {12, 10, 1}};
    const double d2 = origin.distance_squared(other);
    assert(d2 == 117 && origin.distance_squared(origin) == 0);
    const double r = hierarchy::adjust_radius(origin.initial_radius(), 1);
    assert(r*r >= d2 && near_d(hierarchy::adjust_radius(r, -1), 10));
    assert(hierarchy::adjust_radius(1, -2) == 1 && hierarchy::adjust_radius(50000, 2) == 50000);
    origin.include({{3, 4, 0}, {21, 28, 0}});
    assert(origin.initial_radius() == 20);
}

#ifdef _WIN32
static void test_hierarchy_shortcut() {
    using Action = hierarchy::Action;
    hierarchy::Shortcut shortcut;
    bool canvas = false, held = true, other_modifier = false;
    DWORD time = 100;
    Action last = Action::None;
    int holds = 0, steps = 0;
    std::vector<MSG> returned;
    auto replay = [&](const MSG& msg) {
        if (other_modifier) return false;
        returned.push_back(msg);
        return true;
    };
    auto send_message = [&](UINT message, WPARAM key, bool shift_only = false, LPARAM flags = 0) {
        MSG msg{};
        msg.message = message;
        msg.wParam = key;
        msg.lParam = flags;
        msg.time = time;
        return shortcut.filter(msg, shift_only, other_modifier, held, [&]() { ++holds; return canvas; },
            [&](Action action, int delta) {
                if (!canvas) return false;
                last = action;
                steps += delta;
                return true;
            }, replay);
    };
    auto wheel = [&](int delta, bool shift = false) {
        return send_message(WM_MOUSEWHEEL, MAKEWPARAM(shift ? MK_SHIFT : 0, delta), shift);
    };
    assert(!wheel(120));
    assert(!send_message(WM_KEYDOWN, 'W') && !wheel(120));
    canvas = true;
    assert(!send_message(WM_KEYDOWN, 'W', true) && !wheel(120, true));
    assert(send_message(WM_KEYDOWN, 'W'));
    assert(wheel(60) && steps == 0);
    assert(send_message(WM_KEYDOWN, 'W', false, 1L << 30) && holds == 2);
    assert(wheel(60) && steps == 1 && last == Action::Hierarchy);
    assert(wheel(240) && steps == 3);
    assert(wheel(-120) && steps == 2);
    assert(!send_message(WM_KEYDOWN, VK_SHIFT, true) && !wheel(120, true));
    assert(send_message(WM_KEYDOWN, 'W', false, 1L << 30));
    assert(send_message(WM_KEYUP, 'W', false));
    assert(send_message(WM_KEYDOWN, 'W') && wheel(60));
    assert(send_message(WM_KEYUP, 'W') && !wheel(120));
    assert(send_message(WM_KEYDOWN, 'W') && wheel(60) && steps == 2);
    canvas = false;
    assert(!wheel(60) && shortcut.mode == Action::Hierarchy && steps == 2);
    canvas = true;
    assert(wheel(60) && steps == 3 && wheel(-120) && steps == 2);
    assert(send_message(WM_KEYUP, 'W'));
    assert(send_message(WM_KEYDOWN, 'W'));
    assert(!send_message(WM_KEYDOWN, VK_ESCAPE) && !wheel(120));
    assert(!send_message(WM_KEYUP, 'W')); // Unused W returned on Escape.
    assert(returned.size() == 1 && returned.front().wParam == 'W');
    returned.clear();

    assert(send_message(WM_KEYDOWN, 'W') && send_message(WM_KEYDOWN, 'R'));
    assert(last == Action::Proximity && send_message(WM_KEYUP, 'R'));
    assert(wheel(-120) && last == Action::Proximity && steps == 1);
    held = false; // Missed W release.
    assert(!wheel(120) && steps == 1);
    assert(!send_message(WM_KEYDOWN, 'W', true));
    assert(!send_message(WM_KEYUP, 'W', true));
    held = true;
    assert(send_message(WM_KEYDOWN, 'W'));
    assert(!send_message(WM_MOUSEWHEEL, MAKEWPARAM(MK_SHIFT, 120)));
    assert(!send_message(WM_KEYUP, 'W') && !wheel(60));
    assert(!send_message(WM_KEYDOWN, 'V', true) && !wheel(-120, true));
    assert(send_message(WM_KEYDOWN, 'V'));
    time += 2000; // Long holds still own the wheel.
    assert(wheel(-240));
    assert(last == Action::History && steps == -1);
    assert(wheel(120) && steps == 0 && send_message(WM_KEYUP, 'V') && !wheel(120));
    assert(send_message(WM_KEYDOWN, 'V') && wheel(60));
    assert(send_message(WM_KEYUP, 'V') && !send_message(WM_KEYDOWN, 'A'));
    assert(send_message(WM_KEYDOWN, 'V') && send_message(WM_KEYUP, 'V') && !wheel(120));
    assert(send_message(WM_KEYDOWN, 'V'));
    held = false;
    assert(!wheel(60) && !wheel(60) && steps == 0);
    assert(send_message(WM_KEYUP, 'V'));
    held = true;

    // QW uses W as a suffix. Neither the prefix nor a held suffix owns the wheel.
    assert(send_message(WM_KEYDOWN, 'Q') && send_message(WM_KEYUP, 'Q'));
    assert(send_message(WM_KEYDOWN, 'W') && last == Action::SketchLine);
    assert(send_message(WM_KEYDOWN, 'W', false, 1L << 30) && !wheel(120));
    assert(send_message(WM_KEYUP, 'W') && !wheel(-120));
    assert(send_message(WM_KEYDOWN, 'Q') && send_message(WM_KEYDOWN, 'W'));
    assert(last == Action::SketchLine && !wheel(120));
    assert(send_message(WM_KEYUP, 'Q') && send_message(WM_KEYUP, 'W'));
    assert(send_message(WM_KEYDOWN, 'Q') && !wheel(120) && !send_message(WM_KEYUP, 'Q'));
    assert(send_message(WM_KEYDOWN, 'Q') && send_message(WM_KEYUP, 'Q'));
    time += 1600;
    assert(send_message(WM_KEYDOWN, 'W') && wheel(120) && last == Action::Hierarchy);
    assert(send_message(WM_KEYUP, 'W') && !wheel(120));
    assert(send_message(WM_KEYDOWN, 'V') && !send_message(WM_KEYDOWN, VK_SHIFT, true));
    assert(!wheel(120) && !send_message(WM_KEYUP, 'V'));

    auto prefix = [&]() {
        assert(send_message(WM_KEYDOWN, 'V', false));
        assert(send_message(WM_KEYUP, 'V', false));
    };
    const Action expected[] = {Action::Hide, Action::Show, Action::Isolate, Action::Activate, Action::ActivateIsolate, Action::MakeFlat};
    int i = 0;
    for (char key : std::string("DSEARF")) {
        prefix();
        assert(send_message(WM_KEYDOWN, key, false) && last == expected[i++]);
        assert(send_message(WM_KEYDOWN, key, false, 1L << 30));
        assert(send_message(WM_KEYUP, key, false) && !wheel(120));
    }
    returned.clear();
    prefix();
    time += 1600;
    assert(!send_message(WM_KEYDOWN, 'D', false));
    assert(returned.size() == 2 && returned[0].message == WM_KEYDOWN && returned[1].message == WM_KEYUP);
    returned.clear();
    prefix();
    assert(!send_message(WM_KEYDOWN, 'X', false) && !send_message(WM_KEYDOWN, 'A', false));
    assert(returned.size() == 2 && returned[0].wParam == 'V' && returned[1].wParam == 'V');
    returned.clear();
    assert(send_message(WM_KEYDOWN, 'Q') && send_message(WM_KEYUP, 'Q') && shortcut.waiting());
    shortcut.cancel(replay); // Idle timer expiry.
    assert(returned.size() == 2 && returned.front().wParam == 'Q' && !shortcut.waiting());
    returned.clear();
    assert(send_message(WM_KEYDOWN, 'W') && send_message(WM_KEYUP, 'W'));
    assert(returned.size() == 2 && !wheel(120));
    returned.clear();
    // A second chord can start before the previous suffix is released.
    prefix();
    assert(send_message(WM_KEYDOWN, 'D'));
    prefix();
    assert(send_message(WM_KEYDOWN, 'S') && last == Action::Show);
    assert(send_message(WM_KEYUP, 'D') && send_message(WM_KEYUP, 'S') && returned.empty());
    assert(send_message(WM_KEYDOWN, 'W'));
    shortcut = {}; // App deactivation with no key-up.
    assert(!wheel(120));
    assert(send_message(WM_KEYDOWN, 'W') && wheel(120) && send_message(WM_KEYUP, 'W'));
    assert(!wheel(120) && returned.empty());
    assert(send_message(WM_KEYDOWN, 'V'));
    held = false; // A missed key-up must not turn a later D into Hide.
    assert(!send_message(WM_KEYDOWN, 'D') && shortcut.mode == Action::None);
    held = true;
    assert(send_message(WM_KEYDOWN, 'W'));
    other_modifier = true;
    assert(!send_message(WM_KEYDOWN, VK_CONTROL) && returned.empty());
    assert(send_message(WM_KEYDOWN, 'W', false, 1L << 30) && send_message(WM_KEYUP, 'W'));
    assert(!send_message(WM_KEYDOWN, 'Q') && !send_message(WM_KEYDOWN, 'V') && !send_message(WM_KEYDOWN, 'W'));
    assert(!wheel(120));
}
#endif

static void test_export_layout() {
    using ply::Layout;
    using ply::export_layout;
    using ply::flat_part_warning;

    assert(export_layout(false, 0, 0) == Layout::Empty);
    assert(export_layout(false, 0, 1) == Layout::Leaf);
    assert(!flat_part_warning(false, 1, 0, 1));

    // A folded part with a flat solid and optional score surfaces stays paired.
    assert(export_layout(false, 1, 1) == Layout::Leaf);
    assert(!flat_part_warning(false, 2, 1, 1));
    assert(!flat_part_warning(false, 4, 1, 1));

    // An incomplete part can still be sent for display.
    assert(export_layout(false, 1, 0) == Layout::Leaf);
    assert(flat_part_warning(false, 1, 1, 0));
    assert(export_layout(false, 0, 2) == Layout::Assembly);
    assert(flat_part_warning(false, 2, 0, 2));
    assert(export_layout(false, 2, 0) == Layout::Assembly);
    assert(flat_part_warning(false, 2, 2, 0));
    assert(export_layout(false, 1, 2) == Layout::Assembly);
    assert(flat_part_warning(false, 3, 1, 2));
    assert(export_layout(true, 0, 0) == Layout::Assembly);
    assert(!flat_part_warning(true, 0, 0, 0));
    assert(flat_part_warning(true, 1, 0, 0));
    std::puts("Export layout and flat part warning tests OK");
}

int main() {
    test_export_layout();
    test_hierarchy_selection();
    test_make_flat();
    test_visual_history();
    test_proximity();
#ifdef _WIN32
    test_hierarchy_shortcut();
#endif
    std::printf("Make Flat dimensions, hierarchy, proximity, visual history and shortcut self-tests OK\n");
    test_serializer_and_instancing();
    test_mirrored_rigid_transform();
    test_area_calculators();
    test_disk_cache_roundtrip();
    test_parallel_direct_serializer_and_benchmark();
#ifdef _WIN32
    test_http_post_loopback();
#endif
    std::printf("BRP0 C++17 serializer, instancing, parallel emitter & Win32 HTTP POST self-test OK\n");
    return 0;
}
