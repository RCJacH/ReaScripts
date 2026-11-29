-- @noindex
-- Shared source-segmentation invariants for detection, editing and persistence.
local C,Codec,Map=require('avs.config'),require('avs.codec'),require('avs.time_map')
local M={epsilon=Map.epsilon}
function M.finite(v) return type(v)=='number' and v==v and math.abs(v)<math.huge end
function M.validate(segments,source_duration)
  assert(type(segments)=='table' and #segments>0,'No acoustic segments')
  Codec.array(segments)
  assert(source_duration==nil or (M.finite(source_duration) and source_duration>0),'Invalid analyzed source duration')
  local last=0
  for _,s in ipairs(segments) do
    assert(type(s)=='table' and M.finite(s.start) and M.finite(s.finish) and s.finish>s.start,
      'Segment durations must be finite and positive')
    assert(s.start>=0 and math.abs(s.start-last)<=M.epsilon,'Segments must tile the original range')
    assert(C.policies[s.class],'Unknown acoustic category')
    assert(M.finite(s.confidence) and s.confidence>=0 and s.confidence<=1,'Invalid confidence')
    for _,key in ipairs{'manual','manual_classification','manual_boundary'} do
      assert(s[key]==nil or type(s[key])=='boolean','Invalid manual segment metadata')
    end
    assert(not s.manual_classification or s.confidence==1,'Manual classification must have full confidence')
    if source_duration then assert(s.finish<=source_duration+M.epsilon,'Segment outside analyzed source range') end
    last=s.finish
  end
  assert(not source_duration or math.abs(last-source_duration)<=M.epsilon,'Segmentation/source range mismatch')
  return last
end
return M
