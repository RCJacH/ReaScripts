-- @noindex
-- Scoped visual styling. Fonts are attached once, before the first frame.
local M={}
M.palette={background=0x11171FFF,panel=0x1A232FFF,raised=0x263445FF,
  graph=0x101820FF,border=0x344356FF,text=0xE6EDF5FF,muted=0x93A4B9FF,
  accent=0x78BEAEFF,accent_hover=0x94D3C4FF,warning=0xE5B878FF,
  playback=0x3E6E52FF,playback_hover=0x477458FF,playback_active=0x345E45FF,
  playback_label=0x91C9A3FF,
  apply=0x81D8CAFF,apply_hover=0x9BE9DEFF,apply_active=0x65C1B2FF,
  danger=0x93404BFF,danger_hover=0xA24854FF,danger_active=0x7B333DFF}
M.colors={voiced=0x78BA9DFF,mixed=0xB2B575FF,fricative=0x73A8CFFF,
  burst=0xD9B56EFF,closure=0xB594CBFF,aspiration=0x79B8BFFF,
  transition=0xC4A078FF,silence=0x657589FF,ambiguous=0xF06C73FF}
M.names={voiced='Stable voiced',mixed='Mixed voiced / transition',fricative='Fricative',
  burst='Plosive burst',closure='Plosive closure',aspiration='Aspiration',
  transition='Rapid transition',silence='Silence / pause',ambiguous='Ambiguous / other'}
local legend={{'ambiguous','Ambiguous (review)'},{'voiced','Voiced'},{'fricative','Fricative'},
  {'burst','Plosive burst'},{'closure','Closure'},{'mixed','Mixed'},
  {'aspiration','Aspiration'},{'transition','Transition'},{'silence','Silence'}}
function M.legend(I,ctx,app)
  local font=app.ui_fonts and app.ui_fonts.small
  if font then I.PushFont(ctx,font) end
  I.PushStyleVar(ctx,I.StyleVar_ItemSpacing,12,4)
  local available=I.GetContentRegionAvail(ctx)
  local used=0
  for _,entry in ipairs(legend) do
    local width=I.CalcTextSize(ctx,entry[2])
    if used>0 and used+12+width<=available then I.SameLine(ctx); used=used+12
    else used=0 end
    I.TextColored(ctx,M.colors[entry[1]],entry[2]); used=used+width
    M.hint(I,ctx,entry[1]=='ambiguous' and 'Uncertain identification. Assign a category or join a neighboring region.' or M.names[entry[1]])
  end
  I.PopStyleVar(ctx)
  if font then I.PopFont(ctx) end
end
function M.init(I,ctx)
  local fonts={body=I.CreateFont('sans-serif',15),small=I.CreateFont('sans-serif',13),
    heading=I.CreateFont('sans-serif',20,I.FontFlags_Bold)}
  for _,font in pairs(fonts) do I.Attach(ctx,font) end
  return fonts
end
function M.text(I,ctx,app,text,kind,color,wrap)
  local font=app.ui_fonts and app.ui_fonts[kind or 'body']
  if font then I.PushFont(ctx,font) end
  if wrap then I.PushTextWrapPos(ctx,0) end
  I.TextColored(ctx,color or M.palette.text,text)
  if wrap then I.PopTextWrapPos(ctx) end
  if font then I.PopFont(ctx) end
end
function M.hint(I,ctx,text)
  if I.IsItemHovered(ctx) then I.SetTooltip(ctx,text) end
end
function M.push(I,ctx,app)
  local p=M.palette
  local colors={
    {'WindowBg',p.background},{'ChildBg',p.panel},{'PopupBg',p.panel},{'Border',p.border},
    {'Text',p.text},{'TextDisabled',p.muted},{'FrameBg',0x101923FF},
    {'FrameBgHovered',0x2B3C4FFF},{'FrameBgActive',p.raised},
    {'Button',p.raised},{'ButtonHovered',0x354B60FF},{'ButtonActive',0x416076FF},
    {'Header',p.raised},{'HeaderHovered',0x354B60FF},{'HeaderActive',0x416076FF},
    {'CheckMark',p.accent},{'SliderGrab',p.accent},{'SliderGrabActive',p.accent_hover},
    {'Separator',p.border},{'ResizeGrip',0x78BEAE40},{'ResizeGripHovered',0x78BEAE90},
    {'TitleBg',p.background},{'TitleBgActive',p.panel}}
  local vars={{'WindowPadding',16,14},{'FramePadding',10,6},{'ItemSpacing',10,8},
    {'WindowRounding',8},{'ChildRounding',7},{'FrameRounding',4},{'PopupRounding',6},
    {'GrabRounding',3},{'ScrollbarSize',12}}
  for _,v in ipairs(colors) do I.PushStyleColor(ctx,I['Col_'..v[1]],v[2]) end
  for _,v in ipairs(vars) do I.PushStyleVar(ctx,I['StyleVar_'..v[1]],v[2],v[3]) end
  if app.ui_fonts then I.PushFont(ctx,app.ui_fonts.body) end
  return {colors=#colors,vars=#vars,font=app.ui_fonts~=nil}
end
function M.pop(I,ctx,scope)
  if scope.font then I.PopFont(ctx) end
  I.PopStyleVar(ctx,scope.vars); I.PopStyleColor(ctx,scope.colors)
end
local function action_button(I,ctx,label,width,role)
  I.PushStyleColor(ctx,I.Col_Button,M.palette[role])
  I.PushStyleColor(ctx,I.Col_ButtonHovered,M.palette[role..'_hover'])
  I.PushStyleColor(ctx,I.Col_ButtonActive,M.palette[role..'_active'])
  I.PushStyleColor(ctx,I.Col_Text,role=='apply' and M.palette.background or M.palette.text)
  local clicked=I.Button(ctx,label,width or 0)
  I.PopStyleColor(ctx,4)
  return clicked
end
function M.primary(I,ctx,label,width) return action_button(I,ctx,label,width,'apply') end
function M.play_button(I,ctx,label,width) return action_button(I,ctx,label,width,'playback') end
function M.danger_button(I,ctx,label,width) return action_button(I,ctx,label,width,'danger') end
return M
