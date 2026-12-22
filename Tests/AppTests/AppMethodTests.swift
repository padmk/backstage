// Which requests on an app's windows wait while the user works in it.

import HelperLink
import Testing

@testable import App

@Suite struct AppMethodTests {
  // Every element action a tool or a run_actions step can name is a request on an app's windows, and changes the app.
  @Test func actionsWaitForTheUser() {
    for name in actionToolNames {
      let method = AppMethod(rawValue: name)
      #expect(method != nil, "\(name) is not a request on an app's windows")
      #expect(method?.waitsForUser == true, "\(name) does not wait for the user")
    }
  }

  @Test func readsDoNotWaitForTheUser() {
    let reads = AppMethod.allCases.filter { !$0.waitsForUser }.map(\.rawValue)
    #expect(Set(reads) == ["get_window_state", "screenshot", "read_text"])
  }
}

@Suite struct CatalogTests {
  @Test func theToolListNamesEveryAppWithOperations() {
    #expect(Set(appsWithOperations) == Set(appCatalog.filter { !$0.operations.isEmpty }.map(\.name)))
  }
}
