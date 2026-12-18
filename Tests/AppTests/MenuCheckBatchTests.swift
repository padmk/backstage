// The menu check of a tree's elements, answered from the tree's batched read.

import ApplicationServices
import Testing

@testable import App

// A tree's read already holds what the check of an element's actions needs: the check answers from it without asking
// the app again, and what the read could not get still makes it refuse.
@Suite struct BatchedMenuCheckTests {
  @Test func answersFromTheReadAndRefusesWhatItCouldNotGet() {
    let menus = FakeMenus()
    let button = menus.element([kAXRoleAttribute: kAXButtonRole as NSString, "AXHasPopup": true as NSNumber])
    let read: [String: AnyObject] = [kAXRoleAttribute: kAXButtonRole as NSString, kAXEnabledAttribute: true as NSNumber,
                                     "AXHasPopup": false as NSNumber, kAXChildrenAttribute: [] as NSArray]
    // The app would now answer that the button opens a menu; the read said it does not, and the read counts.
    let reader = MenuReader(appName: "Example", copy: menus.copy).answering(from: ElementAttributes(values: read), of: button)
    #expect(visibleActions(["AXPress"], element: button, role: kAXButtonRole, reader: reader) == ["AXPress"])
    // Another element is still asked of the app.
    #expect(throws: Never.self) { try #expect(reader.bool(menus.element(["AXHasPopup": true as NSNumber]), "AXHasPopup")) }

    menus.set(button, "AXHasPopup", false as NSNumber)
    let unreadable = ElementAttributes(values: read.filter { $0.key != "AXHasPopup" }, unreadable: ["AXHasPopup": .cannotComplete])
    let failing = MenuReader(appName: "Example", copy: menus.copy).answering(from: unreadable, of: button)
    #expect(visibleActions(["AXPress", kAXCancelAction], element: button, role: kAXButtonRole, reader: failing) == [kAXCancelAction])
  }
}
