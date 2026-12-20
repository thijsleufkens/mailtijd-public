import Foundation
import Testing
@testable import MailtijdKit

@Suite("WebDAV-XML")
struct DAVXMLTests {
    let calendars = """
    <?xml version="1.0"?>
    <d:multistatus xmlns:d="DAV:" xmlns:cal="urn:ietf:params:xml:ns:caldav" xmlns:x1="http://apple.com/ns/ical/" xmlns:cs="http://calendarserver.org/ns/">
     <d:response>
      <d:href>/remote.php/dav/calendars/thijs/</d:href>
      <d:propstat>
       <d:prop><d:resourcetype><d:collection/></d:resourcetype></d:prop>
       <d:status>HTTP/1.1 200 OK</d:status>
      </d:propstat>
      <d:propstat>
       <d:prop><d:displayname/><x1:calendar-color/></d:prop>
       <d:status>HTTP/1.1 404 Not Found</d:status>
      </d:propstat>
     </d:response>
     <d:response>
      <d:href>/remote.php/dav/calendars/thijs/werk%20agenda/</d:href>
      <d:propstat>
       <d:prop>
        <d:resourcetype><d:collection/><cal:calendar/></d:resourcetype>
        <d:displayname>Werk &amp; zo</d:displayname>
        <x1:calendar-color>#0082C9FF</x1:calendar-color>
        <cs:getctag>http://sabre.io/ns/sync/42</cs:getctag>
        <cal:supported-calendar-component-set><cal:comp name="VEVENT"/><cal:comp name="VTODO"/></cal:supported-calendar-component-set>
       </d:prop>
       <d:status>HTTP/1.1 200 OK</d:status>
      </d:propstat>
     </d:response>
    </d:multistatus>
    """

    @Test func dom() throws {
        let root = try #require(DAVNode.parse(Data("<a:x xmlns:a=\"urn:a\" k=\"v\"> hoi <a:y>1</a:y><b xmlns=\"urn:b\"><![CDATA[<raw>]]></b></a:x>".utf8)))
        #expect(root.namespace == "urn:a")
        #expect(root.name == "x")
        #expect(root.attributes["k"] == "v")
        #expect(root.text == "hoi")
        #expect(root.child("urn:a", "y")?.text == "1")
        #expect(root.child("urn:b", "b")?.text == "<raw>")
        #expect(DAVNode.parse(Data("<kapot>".utf8)) == nil)
    }

    @Test func multistatusAgendas() {
        let rs = MultiStatus.parse(Data(calendars.utf8))
        #expect(rs.count == 2)
        #expect(rs[0].href == "/remote.php/dav/calendars/thijs/")
        #expect(rs[0].prop(DAVNamespace.dav, "displayname") == nil)
        #expect(rs[0].missing.contains("DAV:|displayname"))
        #expect(rs[0].missing.contains("http://apple.com/ns/ical/|calendar-color"))
        let werk = rs[1]
        #expect(werk.href == "/remote.php/dav/calendars/thijs/werk agenda/")
        #expect(werk.prop(DAVNamespace.dav, "displayname")?.text == "Werk & zo")
        #expect(werk.prop(DAVNamespace.apple, "calendar-color")?.text == "#0082C9FF")
        #expect(werk.prop(DAVNamespace.calendarServer, "getctag")?.text == "http://sabre.io/ns/sync/42")
        let rt = werk.prop(DAVNamespace.dav, "resourcetype")
        #expect(rt?.child(DAVNamespace.caldav, "calendar") != nil)
        let comps = werk.prop(DAVNamespace.caldav, "supported-calendar-component-set")?.children(DAVNamespace.caldav, "comp").compactMap { $0.attributes["name"] }
        #expect(comps == ["VEVENT", "VTODO"])
    }

    @Test func calendarDataEnSync() {
        let xml = """
        <?xml version="1.0" encoding="utf-8"?>
        <multistatus xmlns="DAV:" xmlns:C="urn:ietf:params:xml:ns:caldav">
          <response>
            <href>/cal/werk/a.ics</href>
            <propstat><prop><getetag>"abc"</getetag><C:calendar-data>BEGIN:VCALENDAR
        BEGIN:VEVENT
        UID:a
        END:VEVENT
        END:VCALENDAR
        </C:calendar-data></prop><status>HTTP/1.1 200 OK</status></propstat>
          </response>
          <response>
            <href>/cal/werk/weg.ics</href>
            <status>HTTP/1.1 404 Not Found</status>
          </response>
          <sync-token>http://sabre.io/ns/sync/43</sync-token>
        </multistatus>
        """
        let data = Data(xml.utf8)
        let rs = MultiStatus.parse(data)
        #expect(rs.count == 2)
        #expect(rs[0].prop(DAVNamespace.dav, "getetag")?.text == "\"abc\"")
        #expect(rs[0].prop(DAVNamespace.caldav, "calendar-data")?.text.hasPrefix("BEGIN:VCALENDAR\nBEGIN:VEVENT") == true)
        #expect(rs[0].status == nil)
        #expect(rs[1].status == 404)
        #expect(rs[1].properties.isEmpty)
        #expect(MultiStatus.syncToken(data) == "http://sabre.io/ns/sync/43")
        #expect(MultiStatus.syncToken(Data(calendars.utf8)) == nil)
    }

    @Test func geenMultistatus() {
        #expect(MultiStatus.parse(Data("<d:error xmlns:d=\"DAV:\"/>".utf8)).isEmpty)
    }
}
