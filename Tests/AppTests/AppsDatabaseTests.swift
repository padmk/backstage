// Messages' and WhatsApp's chats read from databases made here in their formats, with the columns the readers need.

@testable import App
import Foundation
import Testing

private let messagesTables = """
  CREATE TABLE chat (ROWID INTEGER PRIMARY KEY, guid TEXT, chat_identifier TEXT, display_name TEXT);
  CREATE TABLE chat_message_join (chat_id INTEGER, message_id INTEGER);
  CREATE TABLE message (ROWID INTEGER PRIMARY KEY, text TEXT, attributedBody BLOB, date INTEGER, is_from_me INTEGER,
    handle_id INTEGER, associated_message_type INTEGER, item_type INTEGER, cache_has_attachments INTEGER);
  CREATE TABLE handle (ROWID INTEGER PRIMARY KEY, id TEXT);
  CREATE TABLE chat_handle_join (chat_id INTEGER, handle_id INTEGER);
  """

// One person over iMessage and SMS (chats 1 and 2), two groups that share a name (3 and 4) and two groups that share
// an id (5 and 6). Message 1 keeps its time in seconds, the rest in nanoseconds; 4, 5 and 6 share a time.
private let messagesRows = """
  INSERT INTO handle VALUES (1, '+48111'), (2, '+48222'), (3, '+48333');
  INSERT INTO chat VALUES (1, 'iMessage;-;+48111', '+48111', NULL), (2, 'SMS;-;+48111', '+48111', ''),
    (3, 'iMessage;+;chat1', 'chat1', 'Family'), (4, 'iMessage;+;chat2', 'chat2', 'family'),
    (5, 'iMessage;+;chat7', 'chat7', 'Team'), (6, 'SMS;+;chat7', 'chat7', 'Team B');
  INSERT INTO chat_handle_join VALUES (1, 1), (2, 1), (3, 2), (3, 3), (4, 2), (4, 3), (5, 2), (5, 3), (6, 2), (6, 3);
  INSERT INTO message VALUES
    (1, 'first', NULL, 700000000, 0, 1, 0, 0, 0),
    (2, 'second', NULL, 700000100000000000, 1, 0, 0, 0, 0),
    (3, 'by SMS', NULL, 700000050000000000, 0, 1, 0, 0, 0),
    (4, 'same time a', NULL, 700000200000000000, 0, 1, 0, 0, 0),
    (5, 'same time b', NULL, 700000200000000000, 1, 0, 0, 0, 0),
    (6, 'same time c', NULL, 700000200000000000, 0, 1, 0, 0, 0),
    (7, NULL, NULL, 700000300000000000, 0, 1, 2000, 0, 0),
    (8, 'in a group', NULL, 700000300000000000, 0, 2, 0, 0, 0);
  INSERT INTO chat_message_join VALUES (1, 1), (1, 2), (2, 3), (1, 4), (2, 5), (1, 6), (1, 7), (3, 8);
  """

private func messages(_ result: JSON) -> [JSON] { result["messages"] as? [JSON] ?? [] }
private func ids(_ result: JSON) -> [Int64] { messages(result).compactMap { $0["id"] as? Int64 } }

@Suite struct MessagesDatabaseTests {
  // A new instance for each test, so each reads a database of its own, kept until the test ends.
  private let folder: TemporaryFolder
  private let written: TestDatabase
  private let database: ReadOnlyDatabase

  init() throws {
    folder = try TemporaryFolder()
    written = try TestDatabase(in: folder, messagesTables + messagesRows)
    database = try openMessagesDatabase(at: written.path)
  }

  @Test func onePersonsChatsOverSeveralServicesReadAsOneConversation() throws {
    let result = try readMessagesChat(database, ["chat": "+48111"])
    #expect(ids(result) == [1, 3, 2, 4, 5, 6])
    #expect((result["chat"] as? JSON)?["id"] as? String == "+48111")
    #expect(ids(try readMessagesChat(database, ["chat": "SMS;-;+48111"])) == [3, 5])
  }

  @Test func chatsOfDifferentPeopleStayAmbiguous() throws {
    helperError("ambiguous") { try readMessagesChat(database, ["chat": "family"]) }
    helperError("ambiguous") { try readMessagesChat(database, ["chat": "chat7"]) }
    helperError("not_found") { try readMessagesChat(database, ["chat": "+48999"]) }
    #expect(ids(try readMessagesChat(database, ["chat": "Team B"])) == [])
  }

  @Test func timesInSecondsAndNanosecondsAreTheSameClock() throws {
    let read = messages(try readMessagesChat(database, ["chat": "+48111"]))
    #expect(instant(read.first?["time"]) == Date(timeIntervalSinceReferenceDate: 700_000_000))
    #expect(instant(read.first { $0["id"] as? Int64 == 2 }?["time"]) == Date(timeIntervalSinceReferenceDate: 700_000_100))
    let since = timeText(Date(timeIntervalSinceReferenceDate: 700_000_050))
    let until = timeText(Date(timeIntervalSinceReferenceDate: 700_000_200))
    #expect(ids(try readMessagesChat(database, ["chat": "+48111", "since": since, "until": until])) == [3, 2])
  }

  @Test func pagingBackSkipsAndRepeatsNothingWhenTimesAreEqual() throws {
    var pages: [[Int64]] = []
    var arguments: JSON = ["chat": "+48111", "limit": 2]
    while true {
      let result = try readMessagesChat(database, arguments)
      pages.append(ids(result))
      guard result["earlier"] as? Bool == true, let first = ids(result).first else { break }
      arguments["before"] = Int(first)
    }
    #expect(pages == [[5, 6], [2, 4], [1, 3]])
    helperError("not_found") { try readMessagesChat(database, ["chat": "+48111", "before": 8]) }
  }

  @Test func aBodyArchivedByMessagesIsRead() throws {
    var archived: [UInt8] = [0x04, 0x0B] + Array("streamtyped".utf8) + [0x84, 0x84, 0x08] + Array("NSString".utf8)
    archived += [0x01, 0x94, 0x84, 0x01, 0x2B, 0x08] + Array("archived".utf8) + [0x86]
    try written.insert("INSERT INTO message VALUES (9, NULL, ?1, 700000400000000000, 0, 1, 0, 0, 0)", blob: Data(archived))
    try written.insert("INSERT INTO message VALUES (10, '', ?1, 700000450000000000, 0, 1, 0, 0, 0)", blob: Data(archived))
    // Plain text takes precedence, so an unreadable blob on the same row is never read or flagged.
    try written.insert("INSERT INTO message VALUES (11, 'plain wins', ?1, 700000500000000000, 0, 1, 0, 0, 0)", blob: Data([0xFF, 0x00, 0x01]))
    try written.run("INSERT INTO chat_message_join VALUES (1, 9), (1, 10), (1, 11);")
    let read = messages(try readMessagesChat(database, ["chat": "iMessage;-;+48111"]))
    let byId = Dictionary(uniqueKeysWithValues: read.compactMap { row in (row["id"] as? Int64).map { ($0, row) } })
    #expect(byId[9]?["text"] as? String == "archived")
    #expect(byId[10]?["text"] as? String == "archived")
    #expect(byId[11]?["text"] as? String == "plain wins")
    #expect(byId[11]?["text_unreadable"] == nil)
  }

  @Test func listChatsOrdersLatestFirstWithEmptyChatsLast() throws {
    let listed = try messagesChatList(database, query: nil, limit: 10, contacts: nil)
    let items = listed["chats"] as? [JSON] ?? []
    let orderedIds = items.compactMap { $0["id"] as? String }
    // Chat 3 has msg 8 (700000300s), chat 1 has msg 7/6 (700000300s), chat 2 has msg 5 (700000200s);
    // chats 4, 5, 6 have no messages and must trail all chats with messages.
    #expect(orderedIds.count == 6)
    let withMessages = Set(orderedIds.prefix(3))
    let emptyChats = Set(orderedIds.suffix(3))
    #expect(withMessages == ["iMessage;+;chat1", "iMessage;-;+48111", "SMS;-;+48111"])
    #expect(emptyChats == ["iMessage;+;chat2", "iMessage;+;chat7", "SMS;+;chat7"])
    #expect(orderedIds[2] == "SMS;-;+48111")
    #expect(items.prefix(3).allSatisfy { $0["last_message"] != nil })
    #expect(items.suffix(3).allSatisfy { $0["last_message"] == nil })
  }

  // Each message's attachments in order, read for all messages at once; one marked as having some that has none
  // lists none.
  @Test func attachmentsBelongToTheirMessages() throws {
    try written.run("""
      CREATE TABLE message_attachment_join (message_id INTEGER, attachment_id INTEGER);
      CREATE TABLE attachment (ROWID INTEGER PRIMARY KEY, filename TEXT, mime_type TEXT, transfer_name TEXT);
      INSERT INTO attachment VALUES (1, '~/a.jpg', 'image/jpeg', 'a.jpg'), (2, '~/b.pdf', 'application/pdf', 'b.pdf'),
        (3, '~/c.png', 'image/png', 'c.png');
      INSERT INTO message_attachment_join VALUES (4, 2), (4, 1), (6, 3);
      UPDATE message SET cache_has_attachments = 1 WHERE ROWID IN (2, 4, 6);
      """)
    let read = try openMessagesDatabase(at: written.path)
    let shown = Dictionary(uniqueKeysWithValues: messages(try readMessagesChat(read, ["chat": "iMessage;-;+48111"])).compactMap { item in
      (item["id"] as? Int64).map { ($0, (item["attachments"] as? [JSON])?.compactMap { $0["name"] as? String }) }
    })
    #expect(shown[4] == ["a.jpg", "b.pdf"])
    #expect(shown[6] == ["c.png"])
    #expect(shown[2] == [])
    #expect(shown[1] == .some(nil))
  }

  @Test func aDatabaseWithoutAColumnItReadsIsAnUnknownFormat() throws {
    let other = try TestDatabase(in: folder, messagesTables.replacingOccurrences(of: "attributedBody BLOB, ", with: ""))
    helperError("unsupported_format") { try openMessagesDatabase(at: other.path) }
  }
}

// People Contacts knows, added to the chats above: two Annas with chats of their own, one with an accented name and
// a business sender, which has a name for a handle.
private let contactRows = """
  INSERT INTO handle VALUES (4, '+48444'), (5, 'Anna@Example.com'), (6, '+48555'), (7, 'Orange');
  INSERT INTO chat VALUES (7, 'iMessage;-;+48444', '+48444', NULL), (8, 'iMessage;-;Anna@Example.com', 'Anna@Example.com', NULL),
    (9, 'SMS;-;+48555', '+48555', NULL), (10, 'SMS;-;Orange', 'Orange', NULL);
  INSERT INTO chat_handle_join VALUES (7, 4), (8, 5), (9, 6), (10, 7);
  """

// What a contact lookup would answer, keeping the handles it was asked about.
private final class FakeContacts {
  var asked: [ContactHandle] = []
  private let people: [ContactHandle: HandleContact] = [
    .phone("+48111"): HandleContact(id: "ada", name: "Ada Example"),
    .phone("+48222"): HandleContact(id: "ola", name: "Ola"),
    .phone("+48444"): HandleContact(id: "anna-1", name: "Anna Nowak"),
    .email("anna@example.com"): HandleContact(id: "anna-2", name: "Anna Nowak"),
    .phone("+48555"): HandleContact(id: "zoe", name: "Zoë Łącka"),
  ]

  var lookup: ContactLookup {
    { [self] handle in
      asked.append(handle)
      return people[handle]
    }
  }
}

private func chats(_ result: JSON) -> [JSON] { result["chats"] as? [JSON] ?? [] }
private func chatIds(_ result: JSON) -> [String] { chats(result).compactMap { $0["id"] as? String } }

@Suite struct MessagesContactNameTests {
  private let folder: TemporaryFolder
  private let written: TestDatabase
  private let database: ReadOnlyDatabase
  private let contacts = FakeContacts()

  init() throws {
    folder = try TemporaryFolder()
    written = try TestDatabase(in: folder, messagesTables + messagesRows + contactRows)
    database = try openMessagesDatabase(at: written.path)
  }

  @Test func aQueryFindsOnePersonsChatsByTheirContactName() throws {
    let result = try messagesChatList(database, query: "ada example", limit: 1, contacts: contacts.lookup)
    #expect(result["total"] as? Int == 2)
    #expect(result["has_more"] as? Bool == true)
    #expect(chatIds(result) == ["iMessage;-;+48111"])
    let chat = chats(result).first
    #expect(chat?["name"] as? String == "Ada Example")
    #expect(chat?["participants"] as? [String] == ["+48111"])
    #expect(chat?["contact_names"] as? [String: String] == ["+48111": "Ada Example"])
    #expect(result["note"] == nil)
  }

  @Test func aGroupKeepsItsOwnNameAndListsItsMembersNames() throws {
    let result = try messagesChatList(database, query: "ola", limit: 10, contacts: contacts.lookup)
    #expect(Set(chatIds(result)) == ["iMessage;+;chat1", "iMessage;+;chat2", "iMessage;+;chat7", "SMS;+;chat7"])
    #expect(chatIds(result).first == "iMessage;+;chat1")
    #expect(chats(result).first?["name"] as? String == "Family")
    #expect(chats(result).first?["contact_names"] as? [String: String] == ["+48222": "Ola"])
  }

  @Test func namesMatchWithoutCaseOrAccents() throws {
    #expect(chatIds(try messagesChatList(database, query: "ZOE LACKA", limit: 10, contacts: contacts.lookup)) == ["SMS;-;+48555"])
    let read = try readMessagesChat(database, ["chat": "zoe łacka"], contacts: contacts.lookup)
    #expect((read["chat"] as? JSON)?["id"] as? String == "+48555")
    #expect((read["chat"] as? JSON)?["name"] as? String == "Zoë Łącka")
  }

  @Test func readingByANameMergesOnePersonsChatsOverEachService() throws {
    let result = try readMessagesChat(database, ["chat": "Ada Example"], contacts: contacts.lookup)
    #expect(ids(result) == [1, 3, 2, 4, 5, 6])
    #expect((result["chat"] as? JSON)?["id"] as? String == "+48111")
    #expect((result["chat"] as? JSON)?["name"] as? String == "Ada Example")
    let first = messages(result).first
    #expect(first?["from"] as? String == "+48111")
    #expect(first?["from_name"] as? String == "Ada Example")
    #expect(messages(result).first { $0["from"] as? String == "me" }?["from_name"] == nil)
  }

  @Test func twoPeopleOfTheSameNameAreAmbiguous() throws {
    helperError("ambiguous") { try readMessagesChat(database, ["chat": "Anna Nowak"], contacts: contacts.lookup) }
    let annas = try messagesChatList(database, query: "anna", limit: 10, contacts: contacts.lookup)
    #expect(Set(chatIds(annas)) == ["iMessage;-;+48444", "iMessage;-;Anna@Example.com"])
  }

  @Test func businessSendersAreNotLookedUp() throws {
    let result = try messagesChatList(database, query: "orange", limit: 10, contacts: contacts.lookup)
    #expect(chatIds(result) == ["SMS;-;Orange"])
    #expect(chats(result).first?["name"] as? String == "")
    #expect(chats(result).first?["contact_names"] == nil)
    #expect(Set(contacts.asked) == [.phone("+48111"), .phone("+48222"), .phone("+48333"), .phone("+48444"), .email("anna@example.com"), .phone("+48555")])
  }

  @Test func withoutContactsNothingChangesButAQueryThatFindsNothingSaysWhy() throws {
    let all = try messagesChatList(database, query: nil, limit: 20, contacts: nil)
    #expect(chats(all).allSatisfy { $0["contact_names"] == nil })
    #expect(chats(all).first { $0["id"] as? String == "iMessage;-;+48111" }?["name"] as? String == "")
    #expect(all["note"] == nil)
    let byName = try messagesChatList(database, query: "Ada", limit: 20, contacts: nil)
    #expect(byName["total"] as? Int == 0)
    #expect(byName["note"] is String)
    #expect(try messagesChatList(database, query: "+48111", limit: 20, contacts: nil)["note"] == nil)
    helperError("not_found") { try readMessagesChat(database, ["chat": "Ada Example"]) }
    #expect(messages(try readMessagesChat(database, ["chat": "+48111"])).allSatisfy { $0["from_name"] == nil })
  }
}

private let whatsAppTables = """
  CREATE TABLE ZWACHATSESSION (Z_PK INTEGER PRIMARY KEY, ZCONTACTJID TEXT, ZPARTNERNAME TEXT, ZLASTMESSAGEDATE REAL);
  CREATE TABLE ZWAMESSAGE (Z_PK INTEGER PRIMARY KEY, ZCHATSESSION INTEGER, ZISFROMME INTEGER, ZMESSAGEDATE REAL, ZTEXT TEXT,
    ZMESSAGETYPE INTEGER);
  """

private let whatsAppRows = #"""
  INSERT INTO ZWACHATSESSION VALUES (1, '1@s.whatsapp.net', '100% sure', 700000500), (2, '2@s.whatsapp.net', '100 sure', 700000400),
    (3, '3@s.whatsapp.net', 'a_b', 700000300), (4, '4@s.whatsapp.net', 'axb', 700000200),
    (5, '5@s.whatsapp.net', 'c\d', 700000100), (6, '6@s.whatsapp.net', 'cd', 700000000);
  INSERT INTO ZWAMESSAGE VALUES (1, 1, 0, 700000000, 'one', 0), (2, 1, 1, 700000100, 'two', 0), (3, 1, 0, 700000100, 'three', 0),
    (4, 1, 1, 700000100, 'four', 0), (5, 1, 0, 700000200.5, 'five', 0), (6, 2, 0, 700000100, 'other chat', 0);
  """#

@Suite struct WhatsAppDatabaseTests {
  private let folder: TemporaryFolder
  private let written: TestDatabase
  private let database: WhatsAppDatabase

  init() throws {
    folder = try TemporaryFolder()
    written = try TestDatabase(in: folder, whatsAppTables + whatsAppRows)
    database = try openWhatsAppDatabase(at: written.path)
  }

  @Test func aQueryMatchesPercentUnderscoreAndBackslashLiterally() throws {
    let names = { (query: String) in
      (try whatsAppChatList(database, ["query": query])["chats"] as? [JSON] ?? []).compactMap { $0["name"] as? String }
    }
    #expect(try names("%") == ["100% sure"])
    #expect(try names("_") == ["a_b"])
    #expect(try names("a_b") == ["a_b"])
    #expect(try names(#"\"#) == [#"c\d"#])
    #expect(try names("SURE") == ["100% sure", "100 sure"])
  }

  @Test func pagingBackSkipsAndRepeatsNothingWhenTimesAreEqual() throws {
    var pages: [[Int64]] = []
    var arguments: JSON = ["chat": "1@s.whatsapp.net", "limit": 2]
    while true {
      let result = try whatsAppReadChat(database, arguments)
      pages.append(ids(result))
      guard result["earlier"] as? Bool == true, let first = ids(result).first else { break }
      arguments["before"] = Int(first)
    }
    #expect(pages == [[4, 5], [2, 3], [1]])
    let read = messages(try whatsAppReadChat(database, ["chat": "100% SURE"]))
    #expect(instant(read.first?["time"]) == Date(timeIntervalSinceReferenceDate: 700_000_000))
    let since = timeText(Date(timeIntervalSinceReferenceDate: 700_000_100))
    #expect(ids(try whatsAppReadChat(database, ["chat": "1@s.whatsapp.net", "since": since])) == [2, 3, 4, 5])
  }

  // A group's sender without a contact name goes by the name they gave themselves; a one-to-one chat shows its own name.
  @Test func groupSendersGoByTheirOwnNames() throws {
    let tables = whatsAppTables.replacingOccurrences(of: "ZMESSAGETYPE INTEGER);", with: "ZMESSAGETYPE INTEGER, ZFROMJID TEXT);")
      + "CREATE TABLE ZWAPROFILEPUSHNAME (ZJID TEXT, ZPUSHNAME TEXT);"
    let other = try TestDatabase(in: folder, tables + """
      INSERT INTO ZWACHATSESSION VALUES (1, '9@g.us', 'Team', 700000500), (2, '2@s.whatsapp.net', 'Bob', 700000400);
      INSERT INTO ZWAMESSAGE VALUES (1, 1, 0, 700000000, 'hi', 0, '7@s.whatsapp.net'), (2, 1, 0, 700000100, 'yo', 0, '8@s.whatsapp.net'),
        (3, 1, 1, 700000200, 'mine', 0, NULL), (4, 2, 0, 700000000, 'direct', 0, '2@s.whatsapp.net');
      INSERT INTO ZWAPROFILEPUSHNAME VALUES ('7@s.whatsapp.net', 'Ann'), ('2@s.whatsapp.net', 'Bobby'), ('5@s.whatsapp.net', 'Eve');
      """)
    let opened = try openWhatsAppDatabase(at: other.path)
    #expect(messages(try whatsAppReadChat(opened, ["chat": "9@g.us"])).map { $0["from"] as? String } == ["Ann", "8@s.whatsapp.net", "me"])
    #expect(messages(try whatsAppReadChat(opened, ["chat": "2@s.whatsapp.net"])).map { $0["from"] as? String } == ["Bob"])
  }

  @Test func aDatabaseWithoutAColumnItReadsIsAnUnknownFormat() throws {
    let other = try TestDatabase(in: folder, whatsAppTables.replacingOccurrences(of: ", ZTEXT TEXT", with: ""))
    helperError("unsupported_format") { try openWhatsAppDatabase(at: other.path) }
  }
}
