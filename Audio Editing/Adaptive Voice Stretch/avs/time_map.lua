-- @noindex
-- Pure continuous piecewise-linear maps, in seconds. No implicit extrapolation.
local Codec,Config=require('avs.codec'),require('avs.config')
local M={epsilon=1e-9}
local function finite(v) return type(v)=='number' and v==v and math.abs(v)<math.huge end
function M.validate(map)
  assert(type(map)=='table' and type(map.points)=='table' and #map.points>=2,'A time map needs at least two points')
  Codec.array(map.points)
  local previous
  for _,p in ipairs(map.points) do
    assert(type(p)=='table' and finite(p.source) and finite(p.destination),'Nonfinite time map position')
    assert(p.slope==nil or p.slope==0,'Nonlinear time map slopes are unsupported')
    if previous then
      assert(p.source>previous.source and p.destination>previous.destination,'Time map positions must strictly increase')
    end
    previous=p
  end
  return map
end
function M.new(points) local map={points=Config.copy(points)}; return M.validate(map) end
function M.linear(source_duration,destination_duration)
  return M.new{{source=0,destination=0},{source=source_duration,destination=destination_duration or source_duration}}
end
function M.duration(map) M.validate(map); return map.points[#map.points].destination-map.points[1].destination end
local function evaluate(map,value,input,output)
  assert(finite(value),'Nonfinite interpolation position')
  local p=map.points
  assert(type(p)=='table' and #p>=2,'Invalid time map')
  local first,last=p[1][input],p[#p][input]
  assert(value>=first-M.epsilon and value<=last+M.epsilon,'Position outside time map range')
  if value<=first then return p[1][output] end
  if value>=last then return p[#p][output] end
  local lo,hi=1,#p
  while hi-lo>1 do
    local mid=(lo+hi)//2
    if p[mid][input]<=value then lo=mid else hi=mid end
  end
  if value==p[lo][input] then return p[lo][output] end
  local a,b=p[lo],p[hi]
  return a[output]+(value-a[input])/(b[input]-a[input])*(b[output]-a[output])
end
function M.forward(map,source) return evaluate(map,source,'source','destination') end
function M.inverse(map,destination) return evaluate(map,destination,'destination','source') end
function M.interval(map,a,b)
  assert(finite(a) and finite(b) and b>a,'Invalid mapped source interval')
  return M.forward(map,b)-M.forward(map,a)
end
function M.compose(first,second)
  M.validate(first); M.validate(second)
  local a,b=first.points,second.points
  assert(math.abs(a[1].destination-b[1].source)<=M.epsilon
    and math.abs(a[#a].destination-b[#b].source)<=M.epsilon,'Incompatible composition ranges')
  local positions,seen={},{}
  local function add(x) if not seen[x] then positions[#positions+1]=x; seen[x]=true end end
  for _,p in ipairs(a) do add(p.source) end
  for _,p in ipairs(b) do
    local x=M.inverse(first,p.source)
    -- A boundary evaluated and inverted can return a neighboring float. Snap
    -- only machine-scale coincidences to an existing reference knot; retain all
    -- original reference points, including very short real intervals.
    local lo,hi=1,#a
    while hi-lo>1 do
      local mid=(lo+hi)//2
      if a[mid].destination<=p.source then lo=mid else hi=mid end
    end
    for _,i in ipairs{lo,hi} do
      if math.abs(a[i].destination-p.source)<=8e-15*math.max(1,math.abs(p.source)) then x=a[i].source; break end
    end
    add(x)
  end
  table.sort(positions)
  local points={}
  for _,x in ipairs(positions) do
    points[#points+1]={source=x,destination=M.forward(second,M.forward(first,x))}
  end
  return M.new(points)
end
-- By default compare the functions, including breakpoints in either map. Strict
-- topology comparison is useful when verifying native marker readback.
function M.equal(a,b,tolerance,topology)
  tolerance=tolerance or 1e-7
  if not pcall(M.validate,a) or not pcall(M.validate,b) then return false end
  local ap,bp=a.points,b.points
  if math.abs(ap[1].source-bp[1].source)>tolerance
    or math.abs(ap[#ap].source-bp[#bp].source)>tolerance then return false end
  if topology then
    if #ap~=#bp then return false end
    for i,p in ipairs(ap) do
      if math.abs(p.source-bp[i].source)>tolerance or math.abs(p.destination-bp[i].destination)>tolerance then return false end
    end
    return true
  end
  local function check(points,other)
    for _,p in ipairs(points) do
      local x=math.max(other.points[1].source,math.min(other.points[#other.points].source,p.source))
      if math.abs(p.destination-M.forward(other,x))>tolerance then return false end
    end
    return true
  end
  return check(ap,b) and check(bp,a)
end
function M.encode(map) M.validate(map); return Codec.encode(map) end
function M.decode(text)
  local map,err=Codec.decode(text)
  if not map then return nil,err end
  local ok,message=pcall(M.validate,map)
  if not ok then return nil,message end
  return map
end
return M
