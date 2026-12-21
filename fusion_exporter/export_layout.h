#pragma once

#include <cstddef>

namespace ply {
enum class Layout { Empty, Leaf, Assembly };

// One folded solid and one regular solid form a single part with a flat companion.
constexpr Layout export_layout(bool children, std::size_t sheet, std::size_t regular) {
    if (children || sheet > 1 || regular > 1) return Layout::Assembly;
    return sheet || regular ? Layout::Leaf : Layout::Empty;
}

constexpr const char* flat_part_warning(bool children, std::size_t bodies,
                                        std::size_t sheet, std::size_t regular) {
    if (children && bodies) return "contains both bodies and child components.";
    if (sheet > 1) return "has multiple sheet-metal solids. Put each folded part in its own component.";
    if (regular > 1) return "has multiple regular solids. Check which should be flat companions.";
    if (sheet && !regular) return "has no flat companion. It cannot be laid flat in Ply-Pilot.";
    return nullptr;
}
}
