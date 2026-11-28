// Favicon declaration read budget. Headless.
import AppKit

@MainActor
func runDynamicFaviconTests(root: URL) {
    var budget = FaviconUpdateBudget()
    let now = Date(timeIntervalSince1970: 100)
    check((0..<FaviconUpdateBudget.limit).allSatisfy { _ in budget.take(at: now) }, "bounded declaration reads are available")
    check(!budget.take(at: now.addingTimeInterval(59)), "flood cannot exceed per-document read budget")
    check(budget.take(at: now.addingTimeInterval(60)), "budget recovers after a minute")
    check(!((0..<FaviconUpdateBudget.limit).allSatisfy { _ in budget.take(at: now.addingTimeInterval(-10)) }), "backward clock cannot refill budget")
}
