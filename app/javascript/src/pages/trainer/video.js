// What a pasted video link plays as — pure, no DOM. "embed" plays in a frame
// on the page, "file" in a video tag, and "link" can only be opened.

const YOUTUBE_ID = /^[\w-]{11}$/;
const FILE = /\.(mp4|m4v|mov|webm)$/i;

function parseUrl(raw) {
  const text = String(raw || "").trim();
  if (!text) return null;
  try {
    const url = new URL(/^[a-z][a-z\d+.-]*:/i.test(text) ? text : `https://${text}`);
    return ["http:", "https:"].includes(url.protocol) && url.hostname.includes(".") ? url : null;
  } catch (_e) {
    return null;
  }
}

// "90", "90s" and "1m30s" are all a minute and a half.
function secondsOf(value) {
  const text = String(value || "");
  if (/^\d+s?$/.test(text)) return parseInt(text, 10);
  const [, h, m, s] = /^(?:(\d+)h)?(?:(\d+)m)?(?:(\d+)s)?$/.exec(text) || [];
  return ((parseInt(h, 10) || 0) * 3600) + ((parseInt(m, 10) || 0) * 60) + (parseInt(s, 10) || 0);
}

function youtubeId(url, host) {
  const [first, second] = url.pathname.split("/").filter(Boolean);
  const id = (
    host === "youtu.be" ? first
      : ["shorts", "embed", "live", "v"].includes(first) ? second
        : url.searchParams.get("v")
  );
  return YOUTUBE_ID.test(id || "") ? id : null;
}

function parseVideo(raw) {
  const url = parseUrl(raw);
  if (!url) return null;
  const host = url.hostname.toLowerCase().replace(/^(www|m|music)\./, "");

  if (["youtube.com", "youtu.be", "youtube-nocookie.com"].includes(host)) {
    const id = youtubeId(url, host);
    if (!id) return { kind: "link", link: url.href, site: "YouTube" };
    const start = secondsOf(url.searchParams.get("t") || url.searchParams.get("start"));
    const at = start ? `&start=${start}` : "";
    return {
      kind:  "embed",
      src:   `https://www.youtube-nocookie.com/embed/${id}?playsinline=1&autoplay=1&rel=0${at}`,
      thumb: `https://i.ytimg.com/vi/${id}/hqdefault.jpg`,
      link:  `https://www.youtube.com/watch?v=${id}${start ? `&t=${start}` : ""}`,
      site:  "YouTube",
    };
  }

  const vimeo = ["vimeo.com", "player.vimeo.com"].includes(host) && /\/(\d+)(?:\/(\w+))?/.exec(url.pathname);
  if (vimeo) {
    const hash = vimeo[2] || url.searchParams.get("h");
    return {
      kind: "embed",
      src:  `https://player.vimeo.com/video/${vimeo[1]}?playsinline=1&autoplay=1${hash ? `&h=${encodeURIComponent(hash)}` : ""}`,
      link: url.href,
      site: "Vimeo",
    };
  }

  if (FILE.test(url.pathname)) return { kind: "file", src: url.href, link: url.href, site: "the video" };
  return { kind: "link", link: url.href, site: host };
}

if (typeof module !== "undefined" && module.exports) module.exports = { parseVideo };
