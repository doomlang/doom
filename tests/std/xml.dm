import { parseXml, escapeXml, XmlElement } from "std/xml";
import { assertEqual, assertText } from "std/testing";

function failure(text: str): String {
    return match (parseXml(text)) { Ok(root) => `read ${root}`, Err(error) => error.toString() };
}

test "reads elements" {
    const root = parseXml("\u{FEFF}<?xml version='1.0' encoding=\"UTF-8\"?>\n<!DOCTYPE feed>\n<!-- a > b -->\n<feed xmlns:x=\"urn:x\" lang = 'en'>\n  <item id=\"1\"><title>A &amp; B</title></item>\n  <item id=\"2\"><title><![CDATA[1 < 2]]> yes</title><x:empty/></item>\n</feed>\n<!-- end -->")!;
    assertText(root.name, "feed");
    assertText(root.attribute("lang")!, "en");
    assert(root.attribute("other") == null);
    const items = root.all("item");
    assertEqual(items.length, 2);
    assertText(items[0].textOf("title")!, "A & B");
    assertText(items[1].textOf("title")!, "1 < 2 yes");
    assertEqual(items[1].elements().length, 2);
    assert(root.find("title") == null);
    assertEqual(root.children.length, 2);
}

test "keeps mixed text" {
    const text = "<p>one <b>two</b> three<br/>&#x1F600;&#65;</p>";
    const root = parseXml(text)!;
    assertText(root.text(), "one two three\u{1F600}A");
    assertText(root.toString(), "<p>one <b>two</b> three<br/>\u{1F600}A</p>");
    assertText(parseXml("<a> </a>")!.text(), " ");
    assertText(parseXml("<a>1\r\n2\r3</a>")!.text(), "1\n2\n3");
    assertText(parseXml("<a b='1\n2&#10;3'/>")!.attribute("b")!, "1 2\n3");
    assertText(parseXml("<p><b>a</b> <i>b</i></p>")!.text(), "a b");
}

test "writes documents" {
    let root = XmlElement.new("list");
    root.setAttribute("name", "a \"b\" <c>\n");
    root.setAttribute("n", "1");
    root.setAttribute("n", "2");
    root.add(XmlElement.withText("item", "1 < 2 & 3\u{1}"));
    root.add(XmlElement.new("none"));
    assertText(root.toDocument(), "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<list name=\"a &quot;b&quot; &lt;c&gt;&#10;\" n=\"2\">\n  <item>1 &lt; 2 &amp; 3\u{FFFD}</item>\n  <none/>\n</list>\n");
    const again = parseXml(&root.toDocument())!;
    assertText(again.attribute("name")!, "a \"b\" <c>\n");
    assertEqual(again.children.length, 2);
    assertText(escapeXml("<'\">"), "&lt;'&quot;&gt;");
}

test "reports errors" {
    assertText(failure("<a>\n  <b></c>\n</a>"), "line 2, column 8: expected the end of 'b', found 'c'");
    for (const text of ["", "text", "<a>", "<a", "<a b></a>", "<a b=1/>", "<a b='1/>", "<a b='1'c='2'/>", "<a b='1' b='2'/>", "<a/><b/>", "<a>&x;</a>", "<a>& b</a>",
        "<a>&#0;</a>", "<a>&#xD800;</a>", "<a>&#99999999;</a>", "<a b='<'/>", "<1/>", "<a><!-- </a>", "<a><![CDATA[</a>", "<!DOCTYPE a",
        "<!DOCTYPE a [<!ENTITY b \"c\">]><a>&b;</a>", "<?xml version=\"1.0\" encoding=\"latin1\"?><a/>", "<a/>x"]) {
        assert(parseXml(text).isErr());
    }
}

test "limits depth" {
    parseXml(&`${"<a>".repeat(512)}${"</a>".repeat(512)}`)!;
    assert(failure(&"<a>".repeat(100000)).contains("too deeply"));
}
