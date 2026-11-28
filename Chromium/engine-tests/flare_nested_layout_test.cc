// Standalone geometry/validation checks for the dormant Chromium renderer seam.
// Compile with C++20 or newer and -I pointing to the patched Chromium tree.
#include "components/split_tabs/flare_nested_layout.h"

#include <climits>
#include <cstdlib>
#include <iostream>
#include <limits>
#include <vector>

using Layout = split_tabs::FlareNestedLayout;
using Node = Layout::Node;
using Key = Layout::Key;
using Axis = Layout::Axis;
int checks = 0;
void Expect(bool ok) {
  ++checks;
  if (!ok) {
    std::cerr << "FAILED check " << checks << '\n';
    std::exit(1);
  }
}
Node Leaf(Key key) { return {.key = key}; }
Node Branch(Key key, Axis axis, std::initializer_list<size_t> children,
            std::initializer_list<double> weights) {
  Node n{.key = key, .axis = axis, .child_count = children.size()};
  std::copy(children.begin(), children.end(), n.children.begin());
  std::copy(weights.begin(), weights.end(), n.weights.begin());
  return n;
}
void CheckTiling(const Layout& layout, int width, int height, int gap) {
  const auto geometry = layout.Calculate(width, height, gap);
  Expect(geometry.pane_count == layout.leaves().size());
  Expect(geometry.divider_count == layout.leaves().size() - 1);
  std::vector<Layout::Rect> rects;
  for (size_t i = 0; i < geometry.pane_count; ++i) {
    Expect(geometry.panes[i].key == layout.leaves()[i]);
    rects.push_back(geometry.panes[i].bounds);
  }
  for (size_t i = 0; i < geometry.divider_count; ++i) {
    rects.push_back(geometry.dividers[i].bounds);
  }
  int64_t area = 0;
  for (size_t i = 0; i < rects.size(); ++i) {
    auto a = rects[i];
    Expect(a.x >= 0 && a.y >= 0 && a.width >= 0 && a.height >= 0 &&
           a.width <= width - a.x && a.height <= height - a.y);
    area += int64_t(a.width) * a.height;
    for (size_t j = 0; j < i; ++j) {
      auto b = rects[j];
      Expect(a.width == 0 || a.height == 0 || b.width == 0 || b.height == 0 ||
             a.x + a.width <= b.x || b.x + b.width <= a.x ||
             a.y + a.height <= b.y || b.y + b.height <= a.y);
    }
  }
  Expect(area == int64_t(width) * height);
}
const Node& FindNode(const Layout& layout, Key key) {
  const auto found = std::find_if(layout.nodes().begin(), layout.nodes().end(),
                                 [key](const Node& node) { return node.key == key; });
  Expect(found != layout.nodes().end());
  return *found;
}
void CheckResizeIdentity(const Layout& before, const Layout& after, Key branch,
                         size_t boundary) {
  Expect(before.leaves().size() == after.leaves().size());
  Expect(std::equal(before.leaves().begin(), before.leaves().end(), after.leaves().begin()));
  Expect(before.nodes().size() == after.nodes().size());
  for (size_t i = 0; i < before.nodes().size(); i++) {
    auto expected = before.nodes()[i];
    const auto actual = after.nodes()[i];
    if (expected.key == branch) {
      Expect(actual.weights[boundary - 1] > 0 && actual.weights[boundary] > 0);
      Expect(std::isfinite(actual.weights[boundary - 1]) && std::isfinite(actual.weights[boundary]));
      const double scale = std::max(expected.weights[boundary - 1], expected.weights[boundary]);
      const double old_sum = expected.weights[boundary - 1] / scale + expected.weights[boundary] / scale;
      const double new_sum = actual.weights[boundary - 1] / scale + actual.weights[boundary] / scale;
      Expect(std::abs(old_sum - new_sum) <= 4 * std::numeric_limits<double>::epsilon() * old_sum);
      expected.weights[boundary - 1] = actual.weights[boundary - 1];
      expected.weights[boundary] = actual.weights[boundary];
    }
    Expect(actual == expected);
  }
}
void CheckDividerExtents(const Layout& layout, int width, int height, int gap) {
  const auto geometry = layout.Calculate(width, height, gap);
  for (size_t i = 0; i < geometry.divider_count; i++) {
    const auto& divider = geometry.dividers[i];
    Expect(divider.before_extent >= 0 && divider.after_extent >= 0);
    Expect(divider.before_child > 0 && divider.before_child < FindNode(layout, divider.branch).child_count);
    Expect(divider.before_extent <= (divider.axis == Axis::kHorizontal ? width : height));
    Expect(divider.after_extent <= (divider.axis == Axis::kHorizontal ? width : height));
  }
}
int main() {
  const std::vector<Key> three{1, 2, 3}, four{1, 2, 3, 4};
  std::vector<Node> nested{
      Branch(10, Axis::kHorizontal, {1, 2}, {1, 1}), Leaf(1),
      Branch(11, Axis::kVertical, {3, 4}, {1, 3}), Leaf(2), Leaf(3)};
  auto layout = Layout::Create(nested, three);
  Expect(layout.has_value());
  auto geometry = layout->Calculate(816, 616, 16);
  Expect(geometry.panes[0].bounds == Layout::Rect{0, 0, 400, 616});
  Expect(geometry.panes[1].bounds == Layout::Rect{416, 0, 400, 150});
  Expect(geometry.panes[2].bounds == Layout::Rect{416, 166, 400, 450});
  const std::vector<Node> grid{
      Branch(10, Axis::kVertical, {1, 4}, {1, 1}),
      Branch(11, Axis::kHorizontal, {2, 3}, {1, 1}), Leaf(1), Leaf(2),
      Branch(12, Axis::kHorizontal, {5, 6}, {1, 1}), Leaf(3), Leaf(4)};
  auto grid_layout = Layout::Create(grid, four);
  Expect(grid_layout.has_value());
  geometry = grid_layout->Calculate(816, 616, 16);
  Expect(geometry.panes[3].bounds == Layout::Rect{416, 316, 400, 300});
  const std::vector<Node> flat{
      Branch(10, Axis::kHorizontal, {1, 2, 3, 4}, {1, 2, 3, 4}),
      Leaf(1), Leaf(2), Leaf(3), Leaf(4)};
  auto flat_layout = Layout::Create(flat, four);
  Expect(flat_layout.has_value());
  for (const auto& item : {*layout, *grid_layout, *flat_layout}) {
    for (int width : {0, 1, 3, 15, 100, 801, INT_MAX}) {
      for (int height : {0, 1, 8, 601, INT_MAX}) {
        for (int gap : {0, 1, 16, INT_MAX}) {
          CheckTiling(item, width, height, gap);
        }
      }
    }
  }
  auto invalid = nested;
  invalid[0].children[0] = 0;  // Cycle.
  Expect(!Layout::Create(invalid, three));
  invalid = nested;
  invalid[0].children[0] = 99;
  Expect(!Layout::Create(invalid, three));
  invalid = nested;
  invalid[2].children[1] = 3;  // Shared child, not a tree.
  Expect(!Layout::Create(invalid, three));
  invalid = nested;
  invalid[4].key = 2;
  Expect(!Layout::Create(invalid, three));
  invalid = nested;
  invalid[2].key = 10;
  Expect(!Layout::Create(invalid, three));
  invalid = nested;
  invalid[2].child_count = 1;
  Expect(!Layout::Create(invalid, three));
  invalid = nested;
  invalid[0].child_count = 5;
  Expect(!Layout::Create(invalid, three));
  invalid = nested;
  invalid[1].key = 0;
  Expect(!Layout::Create(invalid, three));
  invalid = nested;
  invalid[0].axis = static_cast<Axis>(77);
  Expect(!Layout::Create(invalid, three));
  invalid = nested;
  invalid.push_back(Leaf(99));
  Expect(!Layout::Create(invalid, three));
  invalid.resize(8);
  Expect(!Layout::Create(invalid, three));
  Expect(!Layout::Create(nested, four));
  Expect(!Layout::Create(nested, std::vector<Key>{3, 2, 1}));
  for (double weight : {0.0, -1.0, std::numeric_limits<double>::infinity(),
                        std::numeric_limits<double>::quiet_NaN()}) {
    invalid = nested;
    invalid[0].weights[0] = weight;
    Expect(!Layout::Create(invalid, three));
  }
  invalid = nested;
  invalid[0].weights = {std::numeric_limits<double>::max(),
                         std::numeric_limits<double>::max()};
  auto extreme = Layout::Create(invalid, three);
  Expect(extreme.has_value());
  CheckTiling(*extreme, INT_MAX, INT_MAX, 16);
  invalid[0].weights[1] = std::numeric_limits<double>::denorm_min();
  extreme = Layout::Create(invalid, three);
  Expect(extreme.has_value());
  CheckTiling(*extreme, INT_MAX, INT_MAX, 16);
  // A divider carries its adjacent subtree extents from the geometry owner.
  geometry = layout->Calculate(816, 616, 16);
  for (size_t i = 0; i < geometry.divider_count; i++) {
    const auto& d = geometry.dividers[i];
    Expect(d.branch == 10 ? d.before_extent == 400 && d.after_extent == 400
                          : d.branch == 11 && d.before_extent == 150 && d.after_extent == 450);
  }
  const auto original = *layout;
  auto resized = layout->WithDividerDelta(10, 1, 100, 816, 616, 16, 100);
  Expect(resized.has_value());
  CheckResizeIdentity(*layout, *resized, 10, 1);
  Expect(resized->Calculate(816, 616, 16).panes[0].bounds.width == 500);
  Expect(*layout == original);
  resized = layout->WithDividerDelta(11, 1, 60, 816, 616, 16, 100);
  Expect(resized.has_value());
  CheckResizeIdentity(*layout, *resized, 11, 1);
  Expect(std::abs(resized->Calculate(816, 616, 16).panes[1].bounds.height - 210) <= 1);
  Expect(FindNode(*resized, 10) == FindNode(*layout, 10));
  resized = grid_layout->WithDividerDelta(10, 1, -100, 816, 616, 16, 100);
  Expect(resized.has_value());
  CheckResizeIdentity(*grid_layout, *resized, 10, 1);
  Expect(std::abs(resized->Calculate(816, 616, 16).panes[0].bounds.height - 200) <= 1);
  resized = grid_layout->WithDividerDelta(12, 1, 100, 816, 616, 16, 100);
  Expect(resized.has_value());
  CheckResizeIdentity(*grid_layout, *resized, 12, 1);
  Expect(resized->Calculate(816, 616, 16).panes[0].bounds == grid_layout->Calculate(816, 616, 16).panes[0].bounds);
  resized = flat_layout->WithDividerDelta(10, 2, 50, 1048, 616, 16, 50);
  Expect(resized.has_value());
  CheckResizeIdentity(*flat_layout, *resized, 10, 2);
  auto before_flat = flat_layout->Calculate(1048, 616, 16);
  auto after_flat = resized->Calculate(1048, 616, 16);
  Expect(after_flat.panes[1].bounds.width == 250 && after_flat.panes[2].bounds.width == 250);
  Expect(after_flat.panes[0].bounds == before_flat.panes[0].bounds && after_flat.panes[3].bounds == before_flat.panes[3].bounds);
  // Maximum finite deltas are clamped without overflow or negative geometry.
  for (double delta : {-std::numeric_limits<double>::max(), std::numeric_limits<double>::max()}) {
    resized = layout->WithDividerDelta(10, 1, delta, 816, 616, 16, 120);
    Expect(resized.has_value());
    CheckResizeIdentity(*layout, *resized, 10, 1);
    auto clamped = resized->Calculate(816, 616, 16);
    Expect(clamped.panes[0].bounds.width >= 119 && clamped.panes[1].bounds.width >= 119);
  }
  Expect(layout->WithDividerDelta(11, 1, 0, 816, 616, 16, 100) == layout);
  for (const auto& item : {*layout, *grid_layout, *flat_layout}) {
    for (int width : {0, 1, 3, 15, 100, 801, INT_MAX}) {
      for (int height : {0, 1, 8, 601, INT_MAX}) {
        for (int gap : {0, 1, 16, INT_MAX}) {
          CheckDividerExtents(item, width, height, gap);
          const auto g = item.Calculate(width, height, gap);
          for (size_t i = 0; i < g.divider_count; i++) {
            const auto& d = g.dividers[i];
            auto changed = item.WithDividerDelta(d.branch, d.before_child, 25, width, height, gap, 120);
            Expect(changed.has_value() == (d.before_extent + d.after_extent > 0));
            if (changed) {
              CheckResizeIdentity(item, *changed, d.branch, d.before_child);
              CheckTiling(*changed, width, height, gap);
            }
          }
        }
      }
    }
  }
  // Bad keys, boundaries, dimensions and non-finite deltas fail without mutation.
  for (Key key : {Key{0}, Key{1}, Key{999}})
    Expect(!layout->WithDividerDelta(key, 1, 25, 816, 616, 16, 100));
  for (size_t boundary : {size_t{0}, size_t{2}, std::numeric_limits<size_t>::max()})
    Expect(!layout->WithDividerDelta(10, boundary, 25, 816, 616, 16, 100));
  for (double delta : {std::numeric_limits<double>::infinity(), -std::numeric_limits<double>::infinity(), std::numeric_limits<double>::quiet_NaN()})
    Expect(!layout->WithDividerDelta(10, 1, delta, 816, 616, 16, 100));
  Expect(!layout->WithDividerDelta(10, 1, 25, -1, 616, 16, 100));
  Expect(!layout->WithDividerDelta(10, 1, 25, 816, -1, 16, 100));
  Expect(!layout->WithDividerDelta(10, 1, 25, 816, 616, -1, 100));
  Expect(!layout->WithDividerDelta(10, 1, 25, 816, 616, 16, -1));
  Expect(!layout->WithDividerDelta(10, 1, 25, 0, 616, 16, 100));
  Expect(*layout == original);
  for (auto pair : {std::array<double, 2>{std::numeric_limits<double>::max(), std::numeric_limits<double>::max()},
                    std::array<double, 2>{std::numeric_limits<double>::max(), std::numeric_limits<double>::denorm_min()},
                    std::array<double, 2>{std::numeric_limits<double>::denorm_min(), std::numeric_limits<double>::denorm_min()},
                    std::array<double, 2>{std::numeric_limits<double>::max(), std::numeric_limits<double>::max() * 0.75},
                    std::array<double, 2>{std::numeric_limits<double>::denorm_min(), std::numeric_limits<double>::denorm_min() * 2}}) {
    auto extreme_nodes = nested;
    extreme_nodes[0].weights[0] = pair[0]; extreme_nodes[0].weights[1] = pair[1];
    const auto extreme_layout = Layout::Create(extreme_nodes, three);
    Expect(extreme_layout.has_value());
    const auto retained = *extreme_layout;
    for (double delta : {-std::numeric_limits<double>::max(), -25.0, 0.0, 25.0, std::numeric_limits<double>::max()}) {
      auto changed = extreme_layout->WithDividerDelta(10, 1, delta, 816, 616, 16, 120);
      Expect(changed.has_value());
      CheckResizeIdentity(*extreme_layout, *changed, 10, 1);
      CheckTiling(*changed, 816, 616, 16);
      Expect(*extreme_layout == retained);
      auto edge = extreme_layout->WithDividerDelta(10, 1, delta, 816, 616, 16, 0);
      Expect(edge.has_value());
      CheckResizeIdentity(*extreme_layout, *edge, 10, 1);
      CheckTiling(*edge, 816, 616, 16);
    }
  }
  std::cout << checks << " nested model/geometry checks passed\n";
}
