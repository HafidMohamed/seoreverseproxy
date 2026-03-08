-- =============================================================================
--  lua/headers.lua
--  REQUEST phase transformer — runs via rewrite_by_lua_file
--  Mirrors Weglot's edge middleware: enrich, filter, detect locale
-- =============================================================================

local ngx      = ngx
local pairs    = pairs
local tostring = tostring
local os_time  = os.time

-- ── Helper: get a shared counter ─────────────────────────────────────────────
local stats = ngx.shared.proxy_stats

-- ── 1. Proxy identification headers ─────────────────────────────────────────
--  These are visible to the origin so it knows traffic came via proxy
ngx.req.set_header("X-Proxy",         "openresty-rp/1.0")
ngx.req.set_header("X-Proxy-Time",    tostring(ngx.now()))
ngx.req.set_header("X-Request-ID",    ngx.var.request_id or "")

-- ── 2. Remove headers that leak internal info ─────────────────────────────
local strip = {
  "X-Internal-Token",
  "X-Debug-Key",
  "X-Admin-Token",
  "CF-Connecting-IP",   -- strip if re-proxying through Cloudflare
}
for _, h in ipairs(strip) do
  ngx.req.clear_header(h)
end

-- ── 3. Locale detection (Weglot-style) ───────────────────────────────────────
--  Read Accept-Language, extract primary language tag, set header
local accept_lang = ngx.req.get_headers()["Accept-Language"] or "en"
-- Accept-Language example: "fr-FR,fr;q=0.9,en-US;q=0.8,en;q=0.7"
local lang = string.match(accept_lang, "^(%a%a%a?)")  -- grab 2-3 char lang code
if lang then
  ngx.req.set_header("X-Detected-Lang", lang)
end

-- ── 4. Country from IP (placeholder — integrate MaxMind GeoIP2 here) ─────────
-- Example with lua-resty-maxminddb:
--   local mmdb = require "resty.maxminddb"
--   if not mmdb.initted() then mmdb.init("/etc/geoip2/GeoLite2-Country.mmdb") end
--   local res = mmdb.lookup(ngx.var.remote_addr)
--   local country = res and res.country and res.country.iso_code or "XX"
--   ngx.req.set_header("X-Country-Code", country)
ngx.req.set_header("X-Country-Code", "XX")   -- replace with GeoIP lookup

-- ── 5. Bot / bad user-agent filter ────────────────────────────────────────────
local ua = ngx.req.get_headers()["User-Agent"] or ""
local bad_agents = {
  "zgrab", "masscan", "python-requests/2%.2", "Go%-http%-client/1%.1",
  "libwww%-perl", "sqlmap", "nikto", "nmap", "w3af",
}
for _, pattern in ipairs(bad_agents) do
  if string.find(ua, pattern) then
    ngx.log(ngx.WARN, "Blocked bad agent: ", ua)
    ngx.exit(ngx.HTTP_FORBIDDEN)
    return
  end
end

-- ── 6. Per-IP rate limiting via shared dict ───────────────────────────────────
local rl      = ngx.shared.rate_limit
local ip      = ngx.var.remote_addr
local key     = "rl:" .. ip
local limit   = 300   -- max requests per window
local window  = 60    -- seconds

local count, err = rl:incr(key, 1, 0, window)
if not count then
  ngx.log(ngx.ERR, "rate_limit dict error: ", err)
elseif count > limit then
  ngx.log(ngx.WARN, "Rate limit exceeded for: ", ip)
  ngx.header["Retry-After"] = tostring(window)
  ngx.exit(429)   -- HTTP 429 Too Many Requests
  return
end

-- ── 7. Request counter (visible in /proxy-info) ────────────────────────────
if stats then
  stats:incr("total_requests", 1, 0)
end

-- ── Done: request proceeds to proxy_pass ─────────────────────────────────────
