--[[
  @author RCJacH
  @description Adaptive Voice Stretch
  @version 0.1.0
  @link Github Repository https://github.com/RCJacH/ReaScript
  @provides
    [nomain] avs/*.lua
  @about
    Change speech duration using native stretch markers, with extra protection
    for consonants. Requires ReaImGui 0.9.3 or newer.

    1. Stop transport, select one audio item, then run the script.
       Use Load selected item when switching to another item.
    2. Click Analyze original source. Review red ambiguous segments first:
       click a segment to assign its category, or right-click to assign/join/split.
    3. Set Playback speed (1.25x = faster, 0.8x = slower) and Adaptivity
       (0% = uniform timing, 100% = speech-aware), then click Apply stretch.
    4. Use Play clip or Play segment to hear the current applied timing.

    Wheel over the graph to zoom; Shift+wheel or middle-drag to scroll.
    Drag the range bar below the graph to scroll, or its ends to zoom.

    Analysis and corrections are saved with the take. Reload view keeps them;
    Reanalyze replaces identification. Save the REAPER project to keep your work.
    After editing markers in REAPER, use Adopt Current Timing for supported edits.
    Settings > Identification > Reset to original mapping restores initial timing
    while keeping segment corrections. More guidance is in Settings > Help.
]]
local folder=debug.getinfo(1,'S').source:sub(2):match('^(.*[/\\])')
package.path=folder..'?.lua;'..package.path
if not reaper.ImGui_GetBuiltinPath then
  reaper.MB('ReaImGui is not loaded, or the loaded version is older than 0.9.3.\n\nIf you just installed its DLL, restart REAPER. Install the complete ReaImGui package using ReaPack in this REAPER installation.','Adaptive Voice Stretch',0)
  return
end
local imgui_path=reaper.ImGui_GetBuiltinPath()..'/imgui.lua'
local loader,loader_error=loadfile(imgui_path)
if not loader then
  reaper.MB('ReaImGui is loaded, but its Lua helper is missing or cannot be read:\n'..imgui_path
    ..'\n\nInstall/reinstall the complete ReaImGui package using ReaPack. Copying only the DLL does not install this helper.\n\nDetails: '
    ..tostring(loader_error),'Adaptive Voice Stretch',0)
  return
end
-- Load the helper from this REAPER installation, avoiding unrelated/cached modules.
local ok,ImGui=pcall(function() return loader()('0.9.3') end)
if not ok then
  reaper.MB('Could not initialize the ReaImGui 0.9.3 compatibility API.\n\n'
    ..tostring(ImGui)..'\n\nIf you just updated ReaImGui, restart REAPER.','Adaptive Voice Stretch',0)
  return
end
local App,UI=require('avs.app'),require('avs.ui')
local app=App.new(reaper)
local ctx=ImGui.CreateContext('Adaptive Voice Stretch')
UI.init(ImGui,ctx,app)
reaper.atexit(function() app:close() end)
app:bind()
local function loop()
  local success,open=xpcall(function()
    if app.closing then return not app:close() end
    app:step()
    if not UI.draw(ImGui,ctx,app) then return not app:close() end
    return true
  end,debug.traceback)
  if not success then
    app:cancel()
    if not app:close() then reaper.defer(loop) end
    reaper.MB(tostring(open),'Adaptive Voice Stretch error',0)
  elseif open then reaper.defer(loop)
  end
end
reaper.defer(loop)
