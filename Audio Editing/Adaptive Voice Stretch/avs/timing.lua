-- @noindex
-- Pure Lua. Segment times are seconds from the start of the original source span.
local Config = require('avs.config')
local Map = require('avs.time_map')
local Segmentation = require('avs.segmentation')
local M = {}
local function clamp(x, lo, hi) return math.max(lo, math.min(hi, x)) end
local function finite(x) return type(x) == 'number' and x == x and math.abs(x) < math.huge end
local consonant = { burst = true, closure = true, fricative = true,
  aspiration = true, transition = true }

M.validate=Segmentation.validate

-- Anchors are segment boundary indices, ending with #segments+1.
function M.anchors(segments, settings)
  settings = settings or Config.analysis
  local result, in_cluster, last = { 1 }, false, 0
  for i, s in ipairs(segments) do
    if consonant[s.class] then
      if not in_cluster and s.confidence >= settings.anchor_confidence then
        if i > 1 and s.start - last >= settings.anchor_spacing then
          result[#result + 1], last = i, s.start
        end
      end
      in_cluster = true
    elseif (s.class == 'voiced' or s.class == 'mixed' or s.class == 'silence')
      and s.finish - s.start >= .020 then
      in_cluster = false
    end
  end
  result[#result + 1] = #segments + 1
  return result
end

-- Bounded water filling. Positive compliance separates preference from flexibility.
function M.solve(rows, first, last, target, field)
  field = field or 'preferred'
  local low, high = 0, 0
  for i = first, last do low, high = low + rows[i].minimum, high + rows[i].maximum end
  if target < low - 1e-9 or target > high + 1e-9 then return nil, low, high end
  target = clamp(target, low, high)
  local function sum(lambda)
    local total = 0
    for i = first, last do
      local r = rows[i]
      total = total + clamp(r[field] + lambda * r.weight, r.minimum, r.maximum)
    end
    return total
  end
  local lo, hi = -1, 1
  while sum(lo) > target + 1e-12 do lo = lo * 2 end
  while sum(hi) < target - 1e-12 do hi = hi * 2 end
  for _ = 1, 70 do
    local mid = (lo + hi) / 2
    if sum(mid) < target then lo = mid else hi = mid end
  end
  local total, out = 0, {}
  for i = first, last do
    local r = rows[i]
    out[i] = clamp(r[field] + (lo + hi) / 2 * r.weight, r.minimum, r.maximum)
    total = total + out[i]
  end
  -- Remove roundoff without violating a bound or concentrating it on a hard burst.
  local residual = target - total
  for i = first, last do
    local r = rows[i]
    local delta = clamp(residual, r.minimum - out[i], r.maximum - out[i])
    out[i], residual = out[i] + delta, residual - delta
    if math.abs(residual) < 1e-12 then break end
  end
  return out, low, high
end

function M.allocate_duration(segments, target, options)
  local duration = M.validate(segments)
  assert(finite(target) and target>0,'Target duration must be positive and finite')
  options = options or {}
  local adaptivity = options.adaptivity == nil and 1 or options.adaptivity
  assert(finite(adaptivity) and adaptivity >= 0 and adaptivity <= 1, 'Invalid adaptivity')
  local R, rows = target / duration, {}
  local policies = options.policies or Config.policies
  for i, s in ipairs(segments) do
    local p, d = assert(policies[s.class]), s.finish - s.start
    local original=options.original_durations and options.original_durations[i] or d
    assert(finite(original) and original>0,'Invalid original safety duration')
    assert(finite(p.compression) and finite(p.expansion) and finite(p.compliance)
      and p.compliance > 0, 'Invalid duration policy')
    local mn, mx = p.min or .001, p.max or math.huge
    assert(finite(mn) and mn > 0 and mn <= 1 and mx >= 1 and mx == mx,
      'Duration bounds must contain the identity ratio')
    local exponent = R < 1 and p.compression or p.expansion
    local strength = adaptivity * s.confidence
    local preferred = d * R + strength * (d * R ^ exponent - d * R)
    local minimum, maximum = original * mn, original * mx
    -- Uncertain classifications approach uniform behavior including soft bounds.
    -- Reliable bursts retain hard protection whenever adaptivity is enabled.
    if s.class ~= 'burst' or s.confidence < .8 or options.protect_plosives == false then
      minimum = math.min(minimum, d * R) * (1 - strength) + minimum * strength
      maximum = math.max(maximum, d * R) * (1 - strength) + maximum * strength
    end
    if s.class == 'silence' then
      -- Policy affects preference, but pauses have no absolute/relative hard caps.
      minimum, maximum = original * .000001, math.huge
    end
    if s.class == 'burst' and options.protect_plosives == false then
      minimum, maximum = math.min(original*.3,d*R), math.max(original*3,d*R)
    end
    if options.accepted_reference then
      -- Explicitly accepted timing is feasible without redefining original safety
      -- ratios. Protect the accepted burst, not a superseded pre-edit duration.
      minimum,maximum=math.min(minimum,d),math.max(maximum,d)
      if s.class=='burst' and s.confidence>=.8 and options.protect_plosives~=false then minimum,maximum=d,d end
    end
    if adaptivity == 0 or R == 1 then minimum, maximum, preferred = d * R, d * R, d * R end
    rows[i] = { original = original, reference = d, preferred = clamp(preferred, minimum, maximum),
      minimum = minimum, maximum = maximum,
      weight = d * (p.compliance * strength + 3 * (1 - strength)) }
  end
  local anchors = options.anchors or M.anchors(segments)
  assert(anchors[1] == 1 and anchors[#anchors] == #segments + 1, 'Missing endpoint anchors')
  local groups = {}
  local function group(a, b)
    local mn, mx = 0, 0
    for i = a, b do mn, mx = mn + rows[i].minimum, mx + rows[i].maximum end
    return { first = a, last = b, minimum = mn, maximum = mx,
      target = (segments[b].finish - segments[a].start) * R }
  end
  for i = 1, #anchors - 1 do
    assert(anchors[i] % 1 == 0 and anchors[i + 1] > anchors[i], 'Invalid timing anchors')
    groups[#groups + 1] = group(anchors[i], anchors[i + 1] - 1)
  end
  local min_total, max_total = 0, 0
  for _, g in ipairs(groups) do min_total, max_total = min_total + g.minimum, max_total + g.maximum end
  if target < min_total - 1e-9 or target > max_total + 1e-9 then
    return nil, { message = 'Requested duration violates the configured hard constraints.',
      minimum_duration = min_total, maximum_duration = max_total,
      minimum_speed = (options.initial_duration or duration) / max_total,
      maximum_speed = (options.initial_duration or duration) / min_total }
  end
  -- Merge only an infeasible interval and its nearest neighboring interval.
  local relaxed, i = {}, 1
  while i <= #groups do
    local g = groups[i]
    if g.target < g.minimum - 1e-9 or g.target > g.maximum + 1e-9 then
      local neighbor
      if i == 1 then neighbor = 2 elseif i == #groups then neighbor = i - 1
      else
        local left, right = groups[i - 1], groups[i + 1]
        local need = g.target < g.minimum and 'compression' or 'expansion'
        local function room(n)
          if need == 'compression' then return n.target - n.minimum end
          return n.maximum - n.target
        end
        neighbor = room(left) >= room(right) and i - 1 or i + 1
      end
      assert(groups[neighbor], 'Allocation feasibility error')
      local a, b = math.min(i, neighbor), math.max(i, neighbor)
      relaxed[#relaxed + 1] = segments[groups[b].first].start
      groups[a] = group(groups[a].first, groups[b].last)
      table.remove(groups, b)
      i = math.max(1, a - 1)
    else i = i + 1 end
  end
  local markers, dest = { { source = 0, destination = 0 } }, 0
  local result = { segments = {}, markers = markers, intervals = groups,
    relaxed_anchors = relaxed, duration = target, relative_multiplier = R }
  for _, g in ipairs(groups) do
    local values = assert(M.solve(rows, g.first, g.last, g.target))
    for j = g.first, g.last do
      local r, s = rows[j], segments[j]
      local value = values[j]
      result.segments[j] = { original = r.original, preferred = r.preferred,
        reference = r.reference, allocated = value, rate = r.reference / value,
        constrained = math.abs(value - r.minimum) < 1e-8 or math.abs(value - r.maximum) < 1e-8,
        minimum = r.minimum, maximum = r.maximum }
      dest = dest + value
      markers[#markers + 1] = { source = s.finish, destination = dest }
    end
  end
  return result
end

-- Original unit-rate entry point retained for existing mathematical callers.
function M.allocate(segments,speed,options)
  local duration=M.validate(segments)
  assert(finite(speed) and speed>=.5 and speed<=2,'Playback speed must be 0.5 to 2')
  local result,err=M.allocate_duration(segments,duration/speed,options)
  if result then result.speed=speed end
  return result,err
end

-- Source segmentation -> reference segment durations -> B -> F = B o M.
function M.from_reference(segments,reference,initial_duration,speed,options)
  local source_duration=M.validate(segments)
  Map.validate(reference)
  assert(finite(initial_duration) and initial_duration>0,'Invalid initial duration')
  assert(finite(speed) and speed>=.5 and speed<=2,'Playback speed must be 0.5 to 2')
  local points=reference.points
  assert(math.abs(points[1].source)<1e-9 and math.abs(points[1].destination)<1e-9
    and math.abs(points[#points].source-source_duration)<1e-8,'Reference does not cover the analyzed source range')
  local opts=Config.copy(options or {})
  local rate=opts.source_rate or source_duration/initial_duration
  assert(finite(rate) and rate>0,'Invalid initial source rate')
  local ref_segments={}
  opts.original_durations={}; opts.initial_duration=initial_duration
  -- Acoustic anchor indices are independent of reference control-point indices.
  opts.anchors=opts.anchors or M.anchors(segments)
  for i,s in ipairs(segments) do
    ref_segments[i]={start=Map.forward(reference,s.start),finish=Map.forward(reference,s.finish),
      class=s.class,confidence=s.confidence}
    opts.original_durations[i]=(s.finish-s.start)/rate
  end
  local target=initial_duration/speed
  local reference_duration=Map.duration(reference)
  -- Avoid roundoff changing a request that exactly returns to accepted timing.
  if math.abs(target-reference_duration)<1e-12 then target=reference_duration end
  local result,err=M.allocate_duration(ref_segments,target,opts)
  if not result then return nil,err end
  result.allocation_map=Map.new(result.markers)
  result.map=target==reference_duration and Config.copy(reference) or Map.compose(reference,result.allocation_map)
  result.markers=result.map.points -- Compatibility alias; not indexed by acoustic segment.
  result.reference_duration=reference_duration; result.speed=speed
  for i,s in ipairs(segments) do
    result.segments[i].source_duration=s.finish-s.start
    result.segments[i].source_rate=(s.finish-s.start)/result.segments[i].allocated
  end
  for i,t in ipairs(result.relaxed_anchors) do result.relaxed_anchors[i]=Map.inverse(reference,t) end
  return result
end
return M
