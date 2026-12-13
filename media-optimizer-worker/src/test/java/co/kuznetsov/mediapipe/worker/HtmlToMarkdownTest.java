package co.kuznetsov.mediapipe.worker;

import org.junit.jupiter.api.Test;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertTrue;

class HtmlToMarkdownTest {

    @Test
    void convertsBasicHtmlToMarkdown() {
        assertEquals("Hello **world**", HtmlToMarkdown.convert("<p>Hello <b>world</b></p>"));
    }

    @Test
    void convertsInlineSvgWithTextElementWithoutFailing() {
        String html = "<p>Icon <svg viewBox=\"0 0 24 24\"><path d=\"M0 0\"/><text>7</text></svg> done</p>";

        String markdown = HtmlToMarkdown.convert(html);

        assertTrue(markdown.contains("Icon"), markdown);
        assertTrue(markdown.contains("done"), markdown);
        assertFalse(markdown.contains("7"), markdown);
    }

    @Test
    void keepsContentOfStrayTextElement() {
        String markdown = HtmlToMarkdown.convert("<p>before <text>label</text> after</p>");

        assertTrue(markdown.contains("before"), markdown);
        assertTrue(markdown.contains("label"), markdown);
        assertTrue(markdown.contains("after"), markdown);
    }

    @Test
    void dropsScriptAndStyleContent() {
        String markdown = HtmlToMarkdown.convert(
            "<p>Body</p><style>.x{color:red}</style><script>var a = 1;</script>");

        assertTrue(markdown.contains("Body"), markdown);
        assertFalse(markdown.contains("color:red"), markdown);
        assertFalse(markdown.contains("var a"), markdown);
    }

    @Test
    void returnsEmptyForBlankInput() {
        assertEquals("", HtmlToMarkdown.convert(""));
        assertEquals("", HtmlToMarkdown.convert("   "));
        assertEquals("", HtmlToMarkdown.convert(null));
    }
}
