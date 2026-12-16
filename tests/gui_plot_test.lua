local G=TREQ('scripts.gui_plot')
local SK=TREQ('scripts.sankey_ui')
local player=game.players[1]
local original=player.get_inventory
player.get_inventory=function(inventory)
  assert(inventory~=defines.inventory.character_armor,'Renderer choice should not inspect armor')
  return original and original(inventory)
end
local root=player.gui.screen.add{type='flow',name='gui_plot_test',direction='vertical'}
local p=G.begin(root,400,200)
p.rect(10,20,30,40,{r=.92,g=.58,b=.30,a=1})
p.line(5,5,390,5,{r=.34,g=.34,b=.35,a=1},1)
p.curve(30,300,40,90,12,{r=.28,g=.59,b=.64,a=1})
p.text(50,10,'test',{r=.76,g=.76,b=.76,a=1},'left')
for _,scale in ipairs({1,1.25,1.5}) do
  local function px(v)local n=(v or 0)*scale;return n<0 and math.ceil(n) or math.floor(n) end
  local cursor=0
  for _,e in ipairs(p.root.children) do cursor=cursor+px(e.style.top_margin)+px(e.style.height)+px(e.style.bottom_margin) end
  assert(cursor==0,'GUI plot primitives moved the next hover target at fractional scale')
end
for _,scale in ipairs({1,1.25,1.5}) do
  local plot=G.begin(root,80,80,nil,scale)
  local orange={r=.92,g=.58,b=.30,a=1}
  local green={112/255,224/255,164/255,1}
  plot.polygon({{3,3},{3,16},{9,9},{9,16},{20,5},{20,16}},orange,16)
  plot.polygon({{25,6},{25,16},{36,6},{36,16}},orange,16)
  plot.polygon({{25,3},{25,6},{36,3},{36,6}},green,16)
  plot.line(3,30,6,30,green,2,false,nil,false,true)
  plot.line(6,30,13,47,green,2,false,nil,true,true)
  plot.line(13,47,13,35,green,2,false,nil,true,true)
  plot.line(13,35,20,35,green,2,false,nil,true,false)
  plot.line(3,70,26,70,orange,2,true)

  local function px(v)
    local n=(v or 0)*scale
    return n<0 and math.ceil(n) or math.floor(n)
  end
  local function pixel(x,y) return y*200+x end
  local filled, stroke, cursor={},{},0
  for _,wrapper in ipairs(plot.root.children) do
    local style=wrapper.style
    local left,top=px(style.left_margin),cursor+px(style.top_margin)
    local sprite=wrapper.children[1]
    if sprite and sprite.sprite~='ssk-plot-background' then
      local right,bottom=left+px(sprite.style.width),top+px(sprite.style.height)
      local pixels=top>=px(30) and top<px(60) and stroke or filled
      for y=top,bottom-1 do
        for x=left,right-1 do pixels[pixel(x,y)]=true end
      end
    end
    cursor=top+px(style.height)+px(style.bottom_margin)
  end
  assert(cursor==0 and plot.root.style.width==80 and plot.root.style.height==80,
    'Joined sprites must preserve the dimensions and cursor used by hover overlays')
  for x=px(3),px(19)-1 do
    assert(filled[pixel(x,px(12))], 'A horizontal strip join lost a device pixel at scale '..scale)
  end
  for y=px(3),px(15)-1 do
    assert(filled[pixel(px(30),y)], 'Adjacent stacked fills lost a device pixel at scale '..scale)
  end
  assert(filled[pixel(px(5),px(70))] and not filled[pixel(px(9),px(70))]
    and filled[pixel(px(12),px(70))], 'Keep the deliberate Used dash gaps open')

  local first=pixel(px(3),px(30))
  assert(stroke[first])
  local queue={first}
  stroke[first]=nil
  local index=1
  while queue[index] do
    local p=queue[index]
    index=index+1
    for _,other in ipairs({p-1,p+1,p-200,p+200}) do
      if stroke[other] then queue[#queue+1]=other; stroke[other]=nil end
    end
  end
  assert(not next(stroke), 'Flat, rising and steep line segments must be connected at scale '..scale)
end
for _,renderer in ipairs{'sprites','poly'} do
  root.clear()
  SK.fill(player,root,{view='focus',focus='item/electronic-circuit',focus_steps=2,renderer=renderer,period=600},1000,700,true)
  local ribbons=storage.sk_render['1:focus'].ribbons
  assert(#ribbons>0)
  for _,r in ipairs(ribbons) do assert((r.ro~=nil)==(renderer=='poly'),'Chart did not use the selected renderer') end
end
root.destroy();player.get_inventory=original
print('GUI PLOT PASS: selected renderer, shared ribbon geometry and exact fractional-scale positioning')
