-- =============================================================================
--  lua/transform.lua
--  RESPONSE body transformer — runs via body_filter_by_lua_file
--  This is the Weglot core: intercepts HTML, injects scripts, rewrites URLs
-- =============================================================================

local ngx    = ngx
local string = string
local type   = type

-- ── Config ────────────────────────────────────────────────────────────────────
local MAX_BODY_SIZE = 1024 * 1024   -- 1MB: skip transform on huge bodies
local INJECT_BEFORE = "</head>"     -- injection point

-- The script that gets injected into every HTML page.
-- Replace this with your actual Weglot API key / analytics / feature scripts.
local INJECT_SCRIPT = [[
<script data-proxy="openresty-rp" data-version="1.0">
  /* ── Injected by OpenResty reverse proxy (transform.lua) ── */
  (function() {
    var meta = document.createElement('meta');
    meta.name = 'x-proxy';
    meta.content = 'openresty-rp-1.0';
    document.head.appendChild(meta);

    /* Example: Weglot-style widget initialisation
    window.WeglotSettings = { api_key: 'YOUR_WEGLOT_API_KEY' };
    var s = document.createElement('script');
    s.src = 'https://cdn.weglot.com/weglot.min.js';
    document.head.appendChild(s);
    */

    /* Example: custom analytics beacon */
    /* fetch('/proxy-track', { method: 'POST', body: JSON.stringify({
        path: location.pathname, lang: navigator.language }) }); */
  })();
</script>
]]

-- ── Helpers ───────────────────────────────────────────────────────────────────
local function is_html()
  local ct = ngx.header["Content-Type"] or ""
  return string.find(ct, "text/html", 1, true) ~= nil
end

local function body_too_large()
  local cl = tonumber(ngx.header["Content-Length"] or 0)
  return cl > MAX_BODY_SIZE
end

-- ── Main body_filter logic ────────────────────────────────────────────────────
--  body_filter_by_lua is called for each output chunk.
--  ngx.arg[1] = current chunk (string or nil)
--  ngx.arg[2] = eof flag (boolean)

local chunk = ngx.arg[1]
local eof   = ngx.arg[2]

-- Fast path: pass through non-HTML responses untouched
if not is_html() then
  return
end

-- Fast path: skip transform on very large responses
if body_too_large() then
  ngx.log(ngx.INFO, "transform.lua: body too large, skipping injection")
  return
end

-- Accumulate response chunks in request context
if type(chunk) == "string" and chunk ~= "" then
  ngx.ctx.body_buf = (ngx.ctx.body_buf or "") .. chunk
  ngx.arg[1] = ""   -- suppress chunk — we'll emit everything at EOF
end

-- At EOF: process and emit the full accumulated body
if eof then
  local body = ngx.ctx.body_buf or ""

  -- ── A. Inject script before </head> ────────────────────────────────────────
  if string.find(body, INJECT_BEFORE, 1, true) then
    body = string.gsub(body, INJECT_BEFORE, INJECT_SCRIPT .. INJECT_BEFORE, 1)
  end

  -- ── B. Rewrite absolute URLs pointing to origin → proxy domain ─────────────
  --  e.g.  href="http://origin.yourdomain.com/page"
  --         → href="https://proxy.yourdomain.com/page"
  --  Reads ORIGIN_HOST and PROXY_HOST from Nginx variables if set in proxy.conf
  local origin_host = ngx.var.proxy_origin_rewrite
  local proxy_host  = ngx.var.host
  if origin_host and proxy_host then
    body = string.gsub(body,
      "https?://" .. origin_host:gsub("%-", "%%-"),
      "https://" .. proxy_host)
  end

  -- ── C. Strip CSP headers that would block our injected script ──────────────
  --  In production, prefer adjusting CSP to add your nonce/hash
  ngx.header["Content-Security-Policy"] = nil

  -- ── D. Update Content-Length ───────────────────────────────────────────────
  ngx.header["Content-Length"] = #body

  -- Emit the transformed body
  ngx.arg[1]       = body
  ngx.ctx.body_buf = nil
end
