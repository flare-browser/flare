// Native tree pruning, live-handle binding and ABI decoder boundary tests.
#include "cef/libcef/browser/chrome/flare_nested_split_wire.h"
#include "components/split_tabs/split_tab_visual_data.h"
#include <cstdlib>
#include <iostream>
#include <limits>
#include <vector>

using Layout = split_tabs::FlareNestedLayout;
using Key = Layout::Key;
using Node = Layout::Node;
using Axis = Layout::Axis;
int checks = 0;
void Expect(bool value) {
  ++checks;
  if (!value) { std::cerr << "FAILED check " << checks << '\n'; std::exit(1); }
}
Node Leaf(Key key) { return {.key = key}; }
Node Branch(Key key, Axis axis, size_t left, size_t right) {
  return {.key = key, .axis = axis, .child_count = 2,
          .children = {left, right}, .weights = {1, 1}};
}
int main() {
  const std::vector<Node> nodes{
      Branch(10, Axis::kVertical, 1, 4),
      Branch(11, Axis::kHorizontal, 2, 3), Leaf(1), Leaf(2),
      Branch(12, Axis::kHorizontal, 5, 6), Leaf(3), Leaf(4)};
  const std::vector<Key> keys{1, 2, 3, 4};
  auto grid = Layout::Create(nodes, keys);
  Expect(grid.has_value());
  for (Key removed : keys) {
    auto three = grid->Removing(removed);
    Expect(three && three->leaves().size() == 3 && three->nodes().size() == 5);
    Expect(std::ranges::find(three->leaves(), removed) == three->leaves().end());
    for (Key second : three->leaves()) {
      auto pair = three->Removing(second);
      Expect(pair && pair->leaves().size() == 2 && pair->nodes().size() == 3);
      for (Key third : pair->leaves()) {
        Expect(!pair->Removing(third));
      }
    }
  }
  auto three = grid->Removing(1);
  auto geometry = three->Calculate(816, 616, 16);
  Expect(geometry.panes[0].key == 2);
  Expect(geometry.panes[0].bounds == Layout::Rect{0, 0, 816, 300});
  Expect(geometry.panes[2].bounds == Layout::Rect{416, 316, 400, 300});
  auto vertical_pair = three->Removing(3);
  Expect(vertical_pair->nodes()[0].key == 10);
  Expect(vertical_pair->nodes()[0].axis == Axis::kVertical);
  auto horizontal_pair = three->Removing(2);
  Expect(horizontal_pair->nodes()[0].key == 12);
  Expect(horizontal_pair->nodes()[0].axis == Axis::kHorizontal);
  split_tabs::SplitTabVisualData visuals;
  Expect(visuals.SetFlareLayout(*grid, std::vector<int32_t>{101, 102, 103, 104}));
  Expect(visuals.flare_leaf_handles()[2] == 103);
  Expect(visuals.SetFlareLayout(*grid, visuals.flare_leaf_handles()));
  Expect(visuals.flare_leaf_handles()[2] == 103);
  const auto before = visuals;
  Expect(!visuals.SetFlareLayout(*grid, std::vector<int32_t>{101, 101, 103, 104}));
  Expect(visuals == before);
  Expect(!visuals.SetFlareLayout(*grid, std::vector<int32_t>{101, 102, 0, 104}));
  Expect(visuals == before);
  Expect(!visuals.SetFlareLayout(*grid, std::vector<int32_t>{101, 102, 103}));
  Expect(visuals == before);
  Expect(visuals.split_layout() == split_tabs::SplitTabLayout::kStacked);

  std::array<FlareSplitNodeV2, 7> wire{};
  for (size_t i = 0; i < nodes.size(); ++i) {
    auto& out = wire[i]; const auto& node = nodes[i];
    out.size = sizeof(out); out.version = 2; out.key = node.key;
    out.axis = node.axis == Axis::kVertical ? 1 : 0;
    out.child_count = node.child_count;
    if (!node.child_count) out.browser_id = static_cast<int32_t>(node.key);
    for (size_t child = 0; child < node.child_count; ++child) {
      out.children[child] = node.children[child]; out.weights[child] = node.weights[child];
    }
  }
  std::vector<uint32_t> leaves;
  Expect(flare_split::Decode(wire.data(), wire.size(), leaves).has_value());
  Expect(leaves == std::vector<uint32_t>{2, 3, 5, 6});
  Expect(!flare_split::Decode(nullptr, 7, leaves));
  Expect(!flare_split::Decode(wire.data(), 8, leaves));
  Expect(!flare_split::Decode(wire.data(), 2, leaves));
  auto malformed = wire;
  malformed[0].size = 79;
  Expect(!flare_split::Decode(malformed.data(), 7, leaves));
  malformed = wire; malformed[0].version = 3;
  Expect(!flare_split::Decode(malformed.data(), 7, leaves));
  malformed = wire; malformed[0].reserved = 1;
  Expect(!flare_split::Decode(malformed.data(), 7, leaves));
  malformed = wire; malformed[0].browser_id = 42;
  Expect(!flare_split::Decode(malformed.data(), 7, leaves));
  malformed = wire; malformed[2].browser_id = 0;
  Expect(!flare_split::Decode(malformed.data(), 7, leaves));
  malformed = wire; malformed[0].axis = 2;
  Expect(!flare_split::Decode(malformed.data(), 7, leaves));
  malformed = wire; malformed[0].child_count = UINT32_MAX;
  Expect(!flare_split::Decode(malformed.data(), 7, leaves));
  malformed = wire; malformed[0].children[0] = UINT32_MAX;
  Expect(!flare_split::Decode(malformed.data(), 7, leaves));
  malformed = wire; malformed[2].weights[3] = 1;
  Expect(!flare_split::Decode(malformed.data(), 7, leaves));
  malformed = wire; malformed[0].weights[0] = std::numeric_limits<double>::infinity();
  Expect(!flare_split::Decode(malformed.data(), 7, leaves));
  malformed = wire; malformed[0].children[0] = 0;
  Expect(!flare_split::Decode(malformed.data(), 7, leaves));
  std::cout << checks << " nested prune/binding/wire checks passed\n";
}
