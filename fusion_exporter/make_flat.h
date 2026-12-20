#pragma once

#include <cmath>

namespace plywood {

// Fusion database lengths are cm. Ply Pilot requires > 0.2 mm between skins.
constexpr double min_depth_cm = 0.02;

inline bool valid_depth(double depth) {
    return std::isfinite(depth) && depth > min_depth_cm;
}

// Signed from the selected plane along its outward normal. A recessed
// face starts below the top of the bounding box.
inline double inward_depth(double height, double center_offset) {
    return height * 0.5 - center_offset;
}

constexpr double tolerance_cm = 1e-4; // 0.001 mm
enum class PlaneRole { Front, Back, StraightWall, Project };

inline PlaneRole plane_role(double alignment, double separation, double depth) {
    if (std::abs(alignment) <= 1e-10) return PlaneRole::StraightWall;
    if (alignment >= 1.0 - 1e-12 && std::abs(separation) <= tolerance_cm)
        return PlaneRole::Front;
    if (alignment <= -1.0 + 1e-12 && std::abs(separation - depth) <= tolerance_cm)
        return PlaneRole::Back;
    // Include intermediate ledges and pocket floors as well as sloping walls.
    return PlaneRole::Project;
}

inline bool straight_bore(double axis_alignment) {
    return std::abs(axis_alignment) >= 1.0 - 1e-12;
}

inline bool matches_plate(double depth, double height, double center_offset,
                          double face_area, double volume) {
    if (!valid_depth(depth) || !(face_area > 0) || !(volume > 0)) return false;
    const double expected = face_area * depth;
    return std::abs(height - depth) <= tolerance_cm &&
           std::abs(center_offset + depth * 0.5) <= tolerance_cm &&
           std::abs(volume - expected) <= expected * 1e-3;
}

} // namespace plywood
