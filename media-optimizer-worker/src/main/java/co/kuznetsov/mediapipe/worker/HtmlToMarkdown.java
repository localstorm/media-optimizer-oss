package co.kuznetsov.mediapipe.worker;

import io.github.furstenheim.CopyDown;
import org.jsoup.Jsoup;
import org.jsoup.nodes.Document;
import org.jsoup.nodes.Element;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;

/**
 * Converts feed HTML to Markdown.
 *
 * <p>CopyDown 1.1 decides whether a node is a text node by comparing its node name against
 * "text"/"#text". Jsoup reports an element's tag name as its node name, so a {@code <text>}
 * element - most often an inline SVG label - looks like a text node to CopyDown and the cast
 * in its {@code WhitespaceCollapser} throws a {@code ClassCastException}. Inline graphics are
 * therefore stripped, and any remaining {@code <text>} element is renamed to {@code <span>},
 * before the markup reaches CopyDown. If a conversion still fails, the plain text of the
 * document is returned so a single malformed entry does not lose its content.</p>
 */
final class HtmlToMarkdown {

    private static final Logger LOG = LoggerFactory.getLogger(HtmlToMarkdown.class);

    private static final String NON_CONTENT_SELECTOR =
        "svg, script, style, noscript, template, iframe, object, embed";
    private static final String TEXT_TAG = "text";
    private static final String INLINE_TAG = "span";

    private HtmlToMarkdown() {
    }

    static String convert(String html) {
        if (html == null || html.isBlank()) {
            return "";
        }

        Document document = Jsoup.parse(html);
        document.select(NON_CONTENT_SELECTOR).remove();
        renameTextElements(document);

        try {
            return new CopyDown().convert(document.body().html()).strip();
        } catch (RuntimeException e) {
            LOG.warn("Markdown conversion failed, using plain text instead: {}", e.toString());
            return document.body().text().strip();
        }
    }

    private static void renameTextElements(Document document) {
        for (Element element : document.getAllElements()) {
            if (TEXT_TAG.equals(element.normalName())) {
                element.tagName(INLINE_TAG);
            }
        }
    }
}
