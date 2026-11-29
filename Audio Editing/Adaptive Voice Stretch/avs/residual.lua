-- @noindex
-- Conditional pitch-period cancellation. Reuses the caller's FFT/window buffers.
local C=require('avs.config')
local M={}
local function clamp(x,lo,hi) return math.max(lo,math.min(hi,x)) end
function M.interpolate(read,index)
  local i=math.floor(index); local u=index-i
  return read(i-1)*(-u*(u-1)*(u-2)/6)+read(i)*((u+1)*(u-1)*(u-2)/2)
    -read(i+1)*((u+1)*u*(u-2)/2)+read(i+2)*((u+1)*u*(u-1)/6)
end
function M.new(count,hann,spectrum)
  local original,delayed,work={},{},{}
  return function(read,start,period,options)
    options=options or {}
    if period<=0 or count/period<C.frication.cancellation_cycles or start-period-4<1
      or (options.source_samples and start+count+2>options.source_samples) then return nil,'coverage' end
    local mean,energy=0,0
    for i=1,count do original[i]=read(start+i-1); mean=mean+original[i] end
    mean=mean/count
    for i=1,count do original[i]=original[i]-mean; energy=energy+original[i]^2 end
    if energy<1e-16 then return nil,'silence' end
    local function corr(lag)
      local cross,ys,ye=0,0,0
      for i=1,count do
        local y=read(start+i-1-lag)
        cross=cross+original[i]*y; ys=ys+y; ye=ye+y*y
      end
      return cross/math.sqrt(math.max(1e-30,energy*math.max(0,ye-ys*ys/count)))
    end
    local center=math.floor(period+.5); local best,best_corr=center,-1
    for lag=math.max(1,center-2),center+2 do
      local value=corr(lag)
      if value>best_corr then best,best_corr=lag,value end
    end
    local a,b,c=corr(best-1),best_corr,corr(best+1)
    local denominator=a-2*b+c
    local fraction=denominator< -1e-10 and clamp(.5*(a-c)/denominator,-.5,.5) or 0
    period=best+fraction
    local cross,ys,ye=0,0,0
    for i=1,count do
      local y=M.interpolate(read,start+i-1-period)
      delayed[i]=y; ys=ys+y; ye=ye+y*y; cross=cross+original[i]*y
    end
    local variance=math.max(0,ye-ys*ys/count)
    local confidence=cross/math.sqrt(math.max(1e-30,energy*variance))
    if confidence<C.frication.pitch_confidence or variance<1e-16 then return nil,'prediction' end
    local gain=cross/variance; local ratio=0
    local ymean=ys/count
    for i=1,count do
      local residual=original[i]-gain*(delayed[i]-ymean)
      ratio=ratio+residual*residual; work[i]=residual*hann[i]
    end
    local power=spectrum(work)
    -- Least-squares centered prediction includes the zero-gain solution, so this
    -- particular energy ratio is [0,1] up to floating-point error, not a probability.
    return {ratio=clamp(ratio/energy,0,1),power=power,period=period,gain=gain,confidence=clamp(confidence,0,1)}
  end
end
return M
