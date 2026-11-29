-- @noindex
-- Pure edits of the original source segmentation. No audio reads or REAPER calls.
local Config,Timing=require('avs.config'),require('avs.timing')
local Validation=require('avs.segmentation')
local M={}
M.validate=Validation.validate
function M.minimum_duration(sample_rate)
  assert(Validation.finite(sample_rate) and sample_rate>0,'Invalid source sample rate')
  return math.max(Config.editing.minimum_duration,1/sample_rate)
end
function M.boundary_limits(segments,index,sample_rate)
  M.validate(segments)
  assert(type(index)=='number' and index%1==0 and index>=1 and index<#segments,'Select an internal boundary')
  local minimum=M.minimum_duration(sample_rate)
  local a,b=segments[index],segments[index+1]
  -- Existing shorter transients may be preserved/expanded, never made shorter.
  local lo,hi=math.min(a.finish,a.start+minimum),math.max(b.start,b.finish-minimum)
  assert(lo<=hi,'Not enough source duration to edit this boundary')
  return lo,hi
end
function M.move_boundary(segments,index,time,sample_rate)
  local lo,hi=M.boundary_limits(segments,index,sample_rate)
  assert(Validation.finite(time) and time>=lo and time<=hi,'Boundary would cross a neighbor or create a segment below the editing minimum')
  local out=Config.copy(segments)
  if time==out[index].finish then return out,index end
  out[index].finish=time; out[index+1].start=time
  for _,i in ipairs{index,index+1} do out[i].manual=true; out[i].manual_boundary=true end
  M.validate(out,segments[#segments].finish)
  return out,index
end
function M.split(segments,index,time,sample_rate)
  M.validate(segments)
  assert(segments[index],'Select a segment first')
  local s=segments[index]; local minimum=M.minimum_duration(sample_rate)
  assert(Validation.finite(time) and time>s.start and time<s.finish
    and time-s.start>=minimum-Validation.epsilon and s.finish-time>=minimum-Validation.epsilon,
    'Split must leave two segments at least the editing minimum duration')
  local out=Config.copy(segments); local right=Config.copy(s)
  out[index].finish=time; right.start=time
  out[index].manual=true; out[index].manual_boundary=true
  right.manual=true; right.manual_boundary=true
  table.insert(out,index+1,right)
  M.validate(out,segments[#segments].finish)
  return out,index+1
end
local protected={burst=true,closure=true}
function M.can_join(a,b)
  return a and b and not protected[a.class] and not protected[b.class] or false
end
function M.at(segments,time)
  if time<=segments[1].start then return 1 end
  for i,s in ipairs(segments) do if time>=s.start and time<s.finish then return i end end
  return #segments
end
function M.next_ambiguous(segments,index,direction)
  for step=1,#segments do
    local i=((index or (direction>0 and 0 or 1))-1+step*direction)%#segments+1
    if segments[i].class=='ambiguous' then return i end
  end
end
local function coalesce(segments)
  local out={}
  for _,s in ipairs(segments) do
    local prev=out[#out]
    if prev and prev.class==s.class and M.can_join(prev,s) then
      local a,b=prev.finish-prev.start,s.finish-s.start
      prev.confidence=(prev.confidence*a+s.confidence*b)/(a+b)
      prev.finish=s.finish; prev.manual=prev.manual or s.manual or nil
      prev.manual_boundary=prev.manual_boundary or s.manual_boundary or nil
      prev.manual_classification=prev.manual_classification and s.manual_classification or nil
    else out[#out+1]=Config.copy(s) end
  end
  return out
end
-- Limit automatic coalescing to the region the user changed. Other detector
-- boundaries stay intact, including all burst and closure boundaries.
local function coalesce_around(segments,index)
  local first,last=index,index
  local class=segments[index].class
  while first>1 and segments[first-1].class==class and M.can_join(segments[first-1],segments[first]) do first=first-1 end
  while last<#segments and segments[last+1].class==class and M.can_join(segments[last],segments[last+1]) do last=last+1 end
  local group={}
  for i=first,last do group[#group+1]=segments[i] end
  local merged=coalesce(group)[1]
  for _=first,last do table.remove(segments,first) end
  table.insert(segments,first,merged)
  return segments,first
end
function M.reclassify(segments,index,class,join_matching)
  Timing.validate(segments)
  assert(Config.policies[class],'Unknown acoustic category')
  assert(segments[index],'Select a segment first')
  local out=Config.copy(segments)
  out[index].class=class; out[index].confidence=1
  out[index].manual=true; out[index].manual_classification=true
  if join_matching then out,index=coalesce_around(out,index) end
  -- The explicit classification applies to the whole receiving/coalesced region.
  out[index].confidence=1; out[index].manual_classification=true
  Timing.validate(out)
  return out,index
end
function M.join(segments,index,direction,join_matching)
  Timing.validate(segments)
  assert(direction==-1 or direction==1,'Invalid join direction')
  local neighbor=index+direction
  assert(M.can_join(segments[index],segments[neighbor]),'Burst and closure boundaries cannot be joined')
  local out=Config.copy(segments)
  -- Joining adopts the neighbor's category and explicitly confirms that decision.
  local class=out[neighbor].class
  local first,last=math.min(index,neighbor),math.max(index,neighbor)
  local merged=Config.copy(out[neighbor])
  merged.start,merged.finish=out[first].start,out[last].finish
  merged.class=class; merged.confidence=1; merged.manual=true; merged.manual_classification=true
  out[first]=merged
  table.remove(out,last)
  if join_matching then out,first=coalesce_around(out,first) end
  out[first].confidence=1; out[first].manual_classification=true
  Timing.validate(out)
  return out,first
end
function M.bridge(segments,max_gap)
  Timing.validate(segments)
  assert(type(max_gap)=='number' and max_gap>0 and max_gap<math.huge,'Invalid gap duration')
  local out,count={},0
  local i=1
  while i<=#segments do
    local s=Config.copy(segments[i])
    local left,right=out[#out],segments[i+1]
    if s.class=='ambiguous' and s.finish-s.start<=max_gap+1e-9
      and left and right and left.class==right.class and left.class~='ambiguous'
      and M.can_join(left,right) then
      local confidence=math.min(left.confidence,right.confidence)
      local a,b,c=left.finish-left.start,s.finish-s.start,right.finish-right.start
      left.confidence=(left.confidence*a+confidence*b+right.confidence*c)/(a+b+c)
      left.finish=right.finish; left.manual=true
      left.manual_classification=nil -- Batch inference is not an explicit class assignment.
      left.manual_boundary=true
      i=i+2; count=count+1
    else out[#out+1]=s; i=i+1 end
  end
  Timing.validate(out)
  return out,count
end
return M
