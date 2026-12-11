// Feeds fixtures through the thread's markdown-lite renderer and prints the
// results as JSON for familiar_markdown_spec.rb. No DOM — renderMarkdown is a pure
// string function.
import {
  renderMarkdown,
  renderIconRefs,
  renderInline,
} from "../../app/javascript/src/pages/familiar/markdown.js";

const cases = {
  underscore_em: "Mostly the household stuff I’d want more of is the _glue_.",
  underscore_mid_sentence: "a little more _structured_ at the edges",
  snake_case_left_alone: "printing game_tray-vase now",
  two_snake_case_words: "laundry_gate and front_door are both closed",
  underscore_in_parens: "(_maybe_) later",
  bullet_list: "Like:\n- one thing\n- two thing\n\nThe big win",
  bullet_then_text: "- only item\nafter",
  asterisk_em_still_works: "that is *very* good",
  bold_still_works: "Sent **game_tray-vase** to the printer",
  inline_code_untouched: "the listener is `item:name:/Permission/` there",
  dash_midline_not_a_list: "it went out - and she has it now",
  md_link: "it's on [your links page](https://ardesian.com/chores/links) now",
  bare_url: "see https://ardesian.com/chores for that",
  url_with_underscores: "https://ardesian.com/a_b_c/d_e",
  url_trailing_period: "it's at https://ardesian.com/chores.",
  javascript_href: "[tap me](javascript:alert(1))",
  data_href: "[tap me](data:text/html,<script>alert(1)</script>)",
  url_in_code_untouched: "run `curl https://ardesian.com/chores` first",
  link_text_escaped: "[<b>x</b>](https://ardesian.com)",
  url_query_amp: "https://ardesian.com/s?a=1&b=2",

  // The daily audit writes `## Counts` and pipe tables — both arrived as
  // literal punctuation before these were added.
  heading_h2: "## Counts\nByte had 40 messages.",
  heading_h1: "# Daily Audit",
  heading_h3: "### Backfills\nnothing to do",
  heading_with_bold: "## **Counts** for today",
  heading_closing_hashes: "## Counts ##\nafter",
  hash_no_space_not_a_heading: "#nothashtag stays",
  hash_midline_not_a_heading: "the count is #4 today",
  table_basic: "| Thread | In | Out |\n|---|---|---|\n| Byte | 40 | 21 |\n| Moss | 6 | 4 |",
  table_aligned: "| Thread | Count |\n|:--|--:|\n| Byte | 40 |",
  table_with_inline: "| Thread | Note |\n|---|---|\n| **Byte** | see `turn.rb` |",
  table_then_text: "| a | b |\n|---|---|\n| 1 | 2 |\nafter the table",
  pipes_without_separator: "a | b\nc | d",
  table_after_heading: "## Counts\n| a | b |\n|---|---|\n| 1 | 2 |",
  list_after_heading: "## Counts\n- one\n- two",

  // Icon references. The id form turns up hand-typed with a space in it, and
  // `[hicon X](...)` would parse as a markdown link without ordering care.
  arcana_embed: "the filaments are [arcana:309?name=PLA] here",
  hicon_by_id: "sent [hicon:24] over",
  hicon_id_spaced: "sent [hicon: 21] over",
  hicon_by_name: "feeding [hicon Fae] now",
  hicon_name_with_spaces: "grabbing a [hicon Mtn Dew Can]",
  ticon: "sweeping [ticon:ti-broom] up",
  ticon_underscore: "on [ticon:ti-fa-clock_o] time",
  hicon_three_in_a_row: "[hicon:21] [hicon:24] [hicon:22]",
  hicon_then_parens: "[hicon Fae](not a link)",
  hicon_in_code_untouched: "write `[hicon Fae]` for that",
  hicon_unknown_shape_left_alone: "[hicon]",

  // Addresses. The first two are the travel notices verbatim - the messages
  // Rocco was looking at when he asked for this.
  addr_time_to_go:
    "Time to go - Eye Follow Up. 21m drive to 11820 S State St Suite 320 Draper, UT, United States.",
  addr_leave_by:
    "Leave by 11:09am for Eye Follow Up - 21m drive to 11820 S State St Suite 320 Draper, UT, United States.",
  addr_grid_style: "Its at 13389 S 5600 W, Herriman, UT 84096 today",
  addr_with_zip4: "13401 Aintree Ave, Draper UT 84020-8887, United States",
  addr_no_zip_comma_state: "220 W 10600 S, Sandy UT 84070",
  addr_at_start: "10014 Opal Cir, Sandy UT 84094, United States",
  addr_in_table: "| Where | When |\n|---|---|\n| 220 W 10600 S, Sandy UT 84070 | 3pm |",
  addr_as_link_text: "[11820 S State St Draper, UT](https://ardesian.com/x)",
  addr_in_code_untouched: "run `curl https://x.com/11820 S State St Draper, UT` first",
  // The sentence boundary: lowercase `pm` is what stops the span.
  addr_not_across_a_sentence: "meet at 5 pm. The clinic is in Draper, UT",
  addr_state_alone_is_not_one: "Ill be there in 20 minutes, UT is fine",
  addr_no_state_no_link: "its at 11820 S State St Suite 320 today",

  // Images, and the `|300` / `|300x200` / `|50%` size caps.
  image_plain: "here ![Photo](/games/setup/1) it is",
  image_width: "![Photo|300](/games/setup/1)",
  image_both: "![Photo|300x200](https://ardesian.com/a.png)",
  image_percent: "![Photo | 50%](/a.png)",
  image_pipe_not_size: "![this|that](/a.png)",
  image_unsafe_src: "![x](javascript:alert(1))",
  image_protocol_relative: "![x](//evil.example/a.png)",
  image_escaped: "![<b>A</b> & B|300](/a.png?x=1&y=2)",
  center_line: "before\n: centered **words** :\nafter",
  center_image: ": ![Photo|50%](/a.png) :",
  center_colon_midline_not_one: "the ratio is 3 : 4 : 5 here",
  image_in_drawer: "+++ Hearth\n![Hearth|400](/a.png)\n+++",

  // Drawers: the same `+++` syntax the server-side Markdown service reads.
  drawer_closed: "Before\n+++ Setup\nDeal seven cards.\n+++\nAfter",
  drawer_open: "+++v Setup\nDeal.\n+++",
  drawer_markdown_inside:
    "+++ Setup for **4**\n## Hearth\n- one\n- two\n\n```\n+++\n```\n+++",
  drawer_nested: "+++ Outer\nA\n+++v Inner\nB\n+++\nC\n+++",
  drawer_unclosed: "+++ Setup\nDeal.",
  drawer_in_fence: "```\n+++ Setup\nDeal.\n+++\n```",
  drawer_after_inline_fence: "run ```ls``` first\n+++ Setup\nDeal.\n+++",
  drawer_escapes_html: "+++ <b>x</b>\n<script>alert(1)</script>\n+++",
};

// The narrow pass, for text that is not markdown - a tool-argument preview.
const refCases = {
  ref_id: "Spellbook.Notify [hicon:24]",
  ref_id_spaced: "Spellbook.Notify [hicon: 21]",
  ref_name: "chore: [hicon Fae] litter",
  ref_escapes_html: "<b>x</b> [hicon:24]",
  ref_leaves_markdown_alone: "a _b_ c **d** [hicon:24]",
  ref_none: "just plain text",
};

// One line, no block constructs: the receipt under a ticked checklist row.
const inlineCases = {
  inline_receipt: "Logged **Rejected** on [Corporate Tools](https://ardesian.com/interviews/12) \u2713",
  inline_bold: "Tracking **Pellworth** \u2713",
  inline_bare_url: "see https://ardesian.com/interviews/12",
  inline_dash_is_not_a_list: "- Done - untick to put it back",
  inline_newline_stays_flat: "first\nsecond",
  inline_heading_is_not_a_heading: "## not a heading",
  inline_escapes_html: "<b>x</b> logged",
  inline_javascript_href: "[tap me](javascript:alert(1))",
  inline_hicon: "fed [hicon Fae] \u2713",
  inline_address: "Leaving for 220 W 10600 S, Sandy UT 84070 \u2713",
};

const out = {};
for (const [name, input] of Object.entries(cases)) out[name] = renderMarkdown(input);
for (const [name, input] of Object.entries(refCases)) out[name] = renderIconRefs(input);
for (const [name, input] of Object.entries(inlineCases)) out[name] = renderInline(input);
process.stdout.write(JSON.stringify(out));
