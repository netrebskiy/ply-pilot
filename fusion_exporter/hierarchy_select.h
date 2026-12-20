#pragma once

#include <algorithm>
#include <cmath>
#include <deque>
#include <utility>
#include <vector>
#ifdef _WIN32
#include <windows.h>
#endif

namespace hierarchy {

// Keep the previous selections only for the duration of one hold.
template<class Entity>
struct History {
    using Selection = std::vector<Entity>;
    std::vector<Selection> previous;
    Entity current{};

    template<class Parent, class Hover, class Apply>
    bool step(bool up, Selection selected, Parent parent, Hover hover, Apply apply) {
        if (current && (selected.size() != 1 || selected.front() != current)) {
            previous.clear();
            current = {};
        }
        if (!up) {
            if (previous.empty() || !apply(previous.back())) return false;
            current = previous.size() == 1 ? Entity{} : previous.back().front();
            previous.pop_back();
            return true;
        }
        if (selected.empty()) {
            Entity hit = hover();
            if (!hit) return false;
            selected.push_back(hit);
        }
        Entity next = parent(selected.front());
        if (next && selected.size() > 1) {
            // Intersect ancestor chains. Never drop unrelated or unsupported items.
            Selection chain;
            for (Entity p = next; p; p = parent(p)) chain.push_back(p);
            for (size_t i = 1; i < selected.size(); ++i) {
                auto common = chain.end();
                for (Entity p = parent(selected[i]); p; p = parent(p)) {
                    common = std::find(chain.begin(), chain.end(), p);
                    if (common != chain.end()) break;
                }
                if (common == chain.end()) return false;
                chain.erase(chain.begin(), common);
            }
            next = chain.front();
        }
        if (!next || !apply(Selection{next})) return false;
        previous.push_back(std::move(selected));
        current = next;
        return true;
    }
};

// One baseline plus 50 reversible changes. A no-op must preserve the redo branch.
template<class State>
struct VisualHistory {
    std::deque<State> states;
    size_t cursor = 0;

    void record(State state) {
        if (!states.empty() && states[cursor] == state) return;
        if (!states.empty()) states.resize(cursor + 1);
        states.push_back(std::move(state));
        if (states.size() > 51) states.pop_front();
        cursor = states.size() - 1;
    }

    template<class Apply>
    void scroll(int steps, Apply apply) {
        if (states.empty()) return;
        const size_t next = std::clamp(int(cursor) + steps, 0, int(states.size()) - 1);
        if (next != cursor && apply(states[cursor], states[next])) cursor = next;
    }
};

struct Bounds {
    double lo[3], hi[3];
    void include(const Bounds& other) {
        for (int i = 0; i < 3; ++i) {
            lo[i] = std::min(lo[i], other.lo[i]);
            hi[i] = std::max(hi[i], other.hi[i]);
        }
    }
    double initial_radius() const {
        return std::max(10.0, 0.5 * std::hypot(hi[0]-lo[0], hi[1]-lo[1], hi[2]-lo[2]));
    }
    double distance_squared(const Bounds& box) const {
        double sum = 0;
        for (int i = 0; i < 3; ++i) {
            const double center = (lo[i] + hi[i]) * 0.5;
            const double d = center - std::clamp(center, box.lo[i], box.hi[i]);
            sum += d * d;
        }
        return sum;
    }
};

inline double adjust_radius(double mm, int steps) {
    return std::clamp(mm * std::pow(1.18, steps), 1.0, 50000.0);
}

enum class Action {
    None, ViewPrefix, SketchPrefix, Hierarchy, Proximity, History,
    Hide, Show, Isolate, Activate, ActivateIsolate, SketchLine, MakeFlat
};

#ifdef _WIN32
struct Shortcut {
    static constexpr DWORD timeout_ms = 1500;
    Action mode = Action::None;
    WPARAM primary = 0;
    bool owned[256]{};
    MSG prefix{}, release{};
    int remainder = 0;

    bool waiting() const { return release.message != 0; }

    void clear_prefix() {
        prefix = {};
        release = {};
    }

    // Return unused taps to their original window. Never replay a committed
    // shortcut, including at the end of a selection or visibility history.
    template<class Replay>
    void cancel(Replay replay) {
        if (prefix.message) {
            const bool sent = replay(prefix);
            if (waiting()) replay(release);
            else if (sent) owned[prefix.wParam] = false; // Real key-up will go to Fusion.
        }
        clear_prefix();
        mode = Action::None;
        primary = 0;
        remainder = 0;
    }

    template<class Begin, class Execute, class Replay>
    bool filter(const MSG& msg, bool shift, bool other_modifier, bool held,
                Begin begin, Execute execute, Replay replay) {
        const WPARAM key = msg.wParam;
        if (waiting() && msg.time - release.time >= timeout_ms) cancel(replay);
        if (msg.message == WM_KEYUP || msg.message == WM_SYSKEYUP) {
            if (key >= 256 || !owned[key]) return false;
            owned[key] = false;
            if (key == primary) {
                primary = 0;
                if (prefix.message) release = msg;
                if (mode != Action::ViewPrefix && mode != Action::SketchPrefix) cancel(replay);
            }
            return true;
        }
        if (msg.message == WM_KEYDOWN) {
            if (key >= 256) return false;
            if (msg.lParam & (1L << 30)) return owned[key];
            if (primary && (key == primary || !held)) { // Lost key-up.
                owned[primary] = false;
                clear_prefix();
                cancel(replay);
            }
            owned[key] = false;
        }
        if (other_modifier || shift || msg.message == WM_SYSKEYDOWN || msg.message == WM_LBUTTONDOWN ||
            msg.message == WM_RBUTTONDOWN || msg.message == WM_MBUTTONDOWN) {
            cancel(replay);
            return false;
        }
        if (msg.message == WM_KEYDOWN) {
            Action action = Action::None;
            if (mode == Action::ViewPrefix) {
                switch (key) {
                case 'D': action = Action::Hide; break;
                case 'S': action = Action::Show; break;
                case 'E': action = Action::Isolate; break;
                case 'A': action = Action::Activate; break;
                case 'R': action = Action::ActivateIsolate; break;
                case 'F': action = Action::MakeFlat; break;
                }
            } else if (mode == Action::SketchPrefix && key == 'W') {
                action = Action::SketchLine;
            } else if (mode == Action::Hierarchy && held && key == 'R') {
                action = Action::Proximity;
            }
            if (action != Action::None) {
                if (!execute(action, 0)) { cancel(replay); return false; }
                clear_prefix();
                owned[key] = true;
                if (action == Action::Proximity) {
                    mode = action;
                    remainder = 0;
                } else cancel(replay);
                return true;
            }
            cancel(replay);
            if (key == 'V') mode = Action::ViewPrefix;
            else if (key == 'Q') mode = Action::SketchPrefix;
            else if (key == 'W') mode = Action::Hierarchy;
            else return false;
            if (!begin()) { mode = Action::None; return false; }
            primary = key;
            owned[key] = true;
            prefix = msg;
            return true;
        }
        if (msg.message != WM_MOUSEWHEEL || mode == Action::None) return false;
        if (!held || !primary || mode == Action::SketchPrefix || (key & (MK_CONTROL | MK_SHIFT))) {
            if (primary && !held) clear_prefix(); // Release happened in another window.
            cancel(replay);
            return false;
        }
        // A wheel event over the browser goes to Fusion without ending a
        // hold or contributing a fractional delta to the next canvas step.
        const Action wheel = mode == Action::ViewPrefix ? Action::History : mode;
        const int delta = remainder + GET_WHEEL_DELTA_WPARAM(msg.wParam);
        if (!execute(wheel, delta / WHEEL_DELTA)) return false;
        mode = wheel;
        remainder = delta % WHEEL_DELTA;
        clear_prefix();
        return true;
    }
};
#endif

} // namespace hierarchy
