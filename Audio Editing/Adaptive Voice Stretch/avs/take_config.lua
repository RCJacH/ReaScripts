-- @noindex
-- Timing compatibility is independent of the take's stretch-quality algorithm.
-- Keep raw settings in snapshots for readback; never change the user's modes.
local M={}
local function integer(value,minimum)
  return type(value)=='number' and value>=minimum and value<math.huge and value%1==0
end
function M.equal(current,previous,key,tolerance)
  if previous[key]==nil then return true end -- Legacy snapshot: unknown setting.
  local a,b=current[key],previous[key]
  if key=='pitch_mode' and integer(a,-1) and integer(b,-1) then
    return true -- Algorithm/submode affects rendering, not source/destination coordinates.
  elseif key=='stretch_flags' and integer(a,0) and integer(b,0)
    and a%8<=6 and b%8<=6 and a//8==b//8 then
    return true -- Only the documented low-three-bit mode override may differ.
  end
  return type(a)=='number' and type(b)=='number' and math.abs(a-b)<=tolerance
end
return M
