package.path = "koreader/homehubcalendar.koplugin/?.lua;" .. package.path
local screen={scaleBySize=function(self,s) return math.floor(s*1.8) end,getWidth=function(self)return self.w end,getHeight=function(self)return self.h end}
local function mock(name)
  local class={name=name}
  function class:extend(o) return setmetatable(o,{__index=self}) end
  function class:new(o)
    setmetatable(o,{__index=self})
    if o.init then o.key_events={};o.ges_events={};o:init() end
    return o
  end
  function class:resetLayout() end
  function class:getSize()
    local h,w=0,0
    if self.dimen then assert(self.dimen.w>0 and self.dimen.h>0);return self.dimen end
    if name:find('buttontable') then return {h=#self.buttons*76} end
    if name:find('span') then return {h=self.width} end
    if self.face then return {w=math.min(self.max_width or self.width, #self.text * self.face), h=self.face*2} end
    for _,c in ipairs(self) do
      w=w+(c:getSize().w or 0)
      if name:find("horizontal") then h=math.max(h,c:getSize().h) else h=h+c:getSize().h end
    end
    return {w=w,h=h+2*(self.bordersize or 0)}
  end
  function class:getScrollbarWidth()return 12 end
  function class:getFace(font,size)return size end
  return class
end
package.loaded.device={screen=screen}
package.loaded["ffi/blitbuffer"]={}
for key in io.open("koreader/homehubcalendar.koplugin/homehub_page.lua"):read("*a"):gmatch('require%("(ui/.-)"%)') do package.loaded[key]=mock(key) end
local Page=require("homehub_page")
local Data=require("homehub_data")
for _,wide in ipairs({true,false}) do
 screen.w=wide and 1448 or 1072;screen.h=wide and 1072 or 1448
 for _,mode in ipairs({"day","week","month","desk"}) do
  local today="2026-11-27"
  local c,i=Data.weekView(nil,today)
  c.days[i]={date=today,events={{title="Test",time="12:30",who="",note="",location=""}}}
  for k=1,18 do
    table.insert(c.days[i].events,{title="Встреча", time=k==1 and "10:00–11:00" or k<=4 and "13:00–14:00" or "15:00–16:00",who="Толя",note="",location=""})
  end
  local hit
  local page=Page:new{mode=mode,now="13:12",cache=c,day_index=i,today=today,landscape=wide,month_days={},buttons=wide and {{}} or {{},{}},set_mode=function()end,select_day=function(d)hit=d end}
  assert(page[1][1]:getSize().h<=screen.h)
  if mode=="day" then
    assert(page.past==1 and page.active==3 and page.pages>=3 and #page.hits<=8)
    if not wide then assert(#page.hits==8) end
    page.details=function(e)hit=e end
    local offset=page.body_y
    for _,row in ipairs(page.hits) do
      assert(offset+row.bottom <= screen.h-page:footer(screen.w):getSize().h)
      page:onDailyTap(nil,{pos={y=offset+row.y+1}})
      assert(hit==row.event)
    end
    page.change_page=function(n,open) hit={n,open} end
    page:onDailyTap(nil,{pos={y=offset+1}})
    assert(hit[1]==1 and hit[2])
    page:onDailySwipe(nil,{direction="north"})
    assert(hit[1]==2)
  end
  if page.grid then
    local g=page.grid
    for k,d in pairs(g.dates) do
      page:onSelectDay(nil,{pos={x=g.x+(k-1)%g.cols*g.w+1,y=g.y+math.floor((k-1)/g.cols)*g.h+1}})
      assert(hit==d)
    end
  end
 end
end
print("screen smoke OK")
