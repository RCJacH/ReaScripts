-- @noindex
-- Length-prefixed data, never executable Lua. Used for compact take P_EXT state.
local M = {}
function M.array(value)
  assert(type(value)=='table','Expected an array')
  local n,count=#value,0
  for k in pairs(value) do
    assert(type(k)=='number' and k%1==0 and k>=1 and k<=n,'Array contains a hole or non-index key')
    count=count+1
  end
  assert(count==n,'Array contains a hole')
  return n
end
function M.encode(value)
  local function enc(v)
    local t = type(v)
    if t == 'number' then
      assert(v == v and math.abs(v) < math.huge, 'Nonfinite cache value')
      local s = string.format('%.17g', v); return 'n' .. #s .. ':' .. s
    elseif t == 'string' then return 's' .. #v .. ':' .. v
    elseif t == 'boolean' then return v and 't' or 'f'
    elseif t == 'table' then
      local keys, out = {}, {}
      for k in pairs(v) do
        assert(type(k)=='number' or type(k)=='string','Unsupported cache key')
        keys[#keys + 1] = k
      end
      table.sort(keys, function(a,b)
        if type(a)~=type(b) then return type(a)<type(b) end
        return a<b
      end)
      out[1] = 'a' .. #keys .. ':'
      for _, k in ipairs(keys) do out[#out + 1] = enc(k); out[#out + 1] = enc(v[k]) end
      return table.concat(out)
    end
    error('Unsupported cache type: ' .. t)
  end
  return enc(value)
end
function M.decode(text)
  if type(text) ~= 'string' or #text > 8 * 1024 * 1024 then return nil, 'Cache too large' end
  local pos, nodes = 1, 0
  local function dec(depth)
    nodes = nodes + 1
    assert(depth < 20 and nodes < 1000000, 'Cache exceeds limits')
    local tag = text:sub(pos, pos); pos = pos + 1
    if tag == 't' then return true elseif tag == 'f' then return false end
    assert(tag == 'a' or tag == 's' or tag == 'n', 'Invalid cache tag')
    local stop = assert(text:find(':', pos, true), 'Truncated cache')
    local size_text = text:sub(pos, stop - 1)
    assert(size_text:match('^%d+$') and #size_text < 9, 'Invalid cache size')
    local size = tonumber(size_text); pos = stop + 1
    if tag == 'a' then
      assert(size < 100000, 'Too many cache entries')
      local t = {}
      for _ = 1, size do
        local k = dec(depth + 1)
        assert(type(k) == 'string' or type(k) == 'number', 'Invalid cache key')
        assert(t[k] == nil, 'Duplicate cache key'); t[k] = dec(depth + 1)
      end
      return t
    end
    assert(pos + size - 1 <= #text, 'Truncated cache string')
    local s = text:sub(pos, pos + size - 1); pos = pos + size
    if tag == 's' then return s end
    local n = assert(tonumber(s), 'Invalid cache number')
    assert(n == n and math.abs(n) < math.huge, 'Nonfinite cache number'); return n
  end
  local ok, value = pcall(dec, 0)
  if not ok then return nil, value end
  if pos ~= #text + 1 then return nil, 'Trailing cache data' end
  return value
end
return M
