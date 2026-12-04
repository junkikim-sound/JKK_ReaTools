-- @noindex
local M = {}
local sin, cos, sqrt, floor = math.sin, math.cos, math.sqrt, math.floor
local min, max, pi = math.min, math.max, math.pi
local sectors, span, image_id = 256, 4.2, 2

function M.new()
    return {rim={}, distance={}, sector={}, palette={}, drops={}, depth={}, scale={}, clock=0, elapsed=0, rest=2.0, envelope=0}
end

local function prepare_grid(s, gfx, size)
    if s.size == size then return end
    gfx.setimgdim(image_id, size, size)
    s.size = size
    for row=0,size-1 do
        for col=0,size-1 do
            local x, y = ((col+0.5)/size-0.5)*span, ((row+0.5)/size-0.5)*span
            local i = row*size+col+1
            s.distance[i] = sqrt(x*x+y*y)
            s.sector[i] = floor((math.atan(y,x)/(2*pi)%1)*sectors+0.5)%sectors
        end
    end
end

-- Sample each breakup once. The same drop keeps its shape as it leaves and returns.
local function begin_breakup(s, level)
    local random=math.random
    local count=random(1,10)
    local bearing=random()*2*pi
    local total=0
    s.elapsed=0
    s.duration=4.1+2.1*random()-0.7*level
    for i=1,count do
        -- A broad distribution allows a dominant drop among much smaller neighbors.
        local radius=0.075+0.82*random()^3
        total=total+radius*radius
        s.drops[i]={
            angle=bearing+(i-1+(random()-0.5)*0.85)*2*pi/count,
            radius=radius, delay=0.23*random(), twist=(random()-0.5)*0.43,
            aspect=1+0.48*random(), taper=(random()-0.5)*0.78,
            bend=(random()-0.5)*0.78, tilt=random()*2*pi,
            swing=(random()-0.5)*1.8, wobble=random()*2*pi,
            reach=0.15+0.27*random(),
        }
    end
    -- Limit total transferred area without flattening the relative sizes.
    local scale=min(1,sqrt(0.81/total))
    for _,d in ipairs(s.drops) do d.radius=d.radius*scale end
end

local function update_surface(s, now, motion, bass, volume, spike)
    local dt=min(0.15,max(0,now-(s.time or now)))
    s.time,s.clock=now,s.clock+dt
    local level=1-math.exp(-max(0,bass,volume))
    local onset=level-s.envelope
    s.envelope=s.envelope+onset*(1-math.exp(-6*dt))
    if not s.duration then
        s.rest=s.rest-dt
        if s.rest<=0 or (s.rest<0.8 and onset>0.15) then begin_breakup(s,level) end
    end
    local area=0
    if s.duration then
        s.elapsed=s.elapsed+dt
        local phase=s.elapsed/s.duration
        for _,d in ipairs(s.drops) do
            local localPhase=max(0,min(1,(phase-d.delay)/(0.8-d.delay*0.35)))
            d.lift=sin(pi*localPhase)^2
            d.r=d.radius*d.lift
            area=area+d.r*d.r
        end
        if phase>=1 then
            s.duration=nil
            s.rest=1.9+3.9*math.random()
            s.drops={}
        end
    end
    local body=sqrt(max(0.15,1-area))
    -- Leave room in the texture for both halves of a large split.
    local zoom=1/(1+0.48*area)
    body=body*zoom
    for _,d in ipairs(s.drops) do
        local angle=d.angle+d.twist*d.lift
        d.r=d.r*zoom
        local wave=sin(d.wobble+s.elapsed*1.6)
        d.stretch=d.aspect*(1+0.065*wave)
        d.curve=d.bend*(0.8+0.2*wave)
        local orientation=d.tilt+d.swing*d.lift+0.14*wave
        d.ux,d.uy=cos(orientation),sin(orientation)
        -- Bound the rotated, tapered outline, including its curved centerline.
        local cross=(1+math.abs(d.taper)+math.abs(d.curve))/d.stretch
        local boundX=d.r*sqrt((d.stretch*d.ux)^2+(cross*d.uy)^2)+d.r*math.abs(d.curve*d.uy)/d.stretch
        local boundY=d.r*sqrt((d.stretch*d.uy)^2+(cross*d.ux)^2)+d.r*math.abs(d.curve*d.ux)/d.stretch
        d.extent=max(boundX,boundY)
        local travel=body*(0.77+0.23*d.lift)+d.r+d.reach*zoom*d.lift
        travel=min(travel,(span/2-boundX-0.05)/max(0.001,math.abs(cos(angle))),
            (span/2-boundY-0.05)/max(0.001,math.abs(sin(angle))))
        d.x,d.y=cos(angle)*travel,sin(angle)*travel
    end
    -- Slow interference gives long, almost still intervals even with audio present.
    local tide=0.5-0.5*cos(s.clock*0.53+0.8*sin(s.clock*0.24))
    local strength=tide*tide*(0.86+0.14*level)
    for i=0,sectors-1 do
        local a=2*pi*i/sectors
        local phase=a+0.09*sin(2*a+motion*0.6)
        local swell=0.068*sin(3*phase+motion)+0.045*cos(4*a-motion*0.8)
        local ripple=0.032*(0.65+0.35*cos(s.clock*0.71))*cos(6*phase+motion*0.9)
        s.rim[i]=body*(1+0.009*sin(2*a+motion)+strength*(swell+ripple*(1+spike)))
    end
    return body
end

-- Composite the same translucent color layers used by Original into a lookup
-- table, so the body and a separated drop share the user's three theme colors.
local function update_palette(s, colors)
    local previous=s.colors
    if previous then
        local same=true
        for i=1,12 do if previous[i]~=colors[i] then same=false break end end
        if same then return end
    end
    s.colors=colors
    local r,g,b,a=0,0,0,0
    for i=255,0,-1 do
        local t=i/255
        local from=t<0.5 and 1 or 5
        local mix=((t<0.5 and t or t-0.5)*2)^1.2
        local function channel(k)
            return colors[from+k]+(colors[from+4+k]-colors[from+k])*mix
        end
        local alpha=1-(1-channel(3))^(25/256)
        local keep=1-alpha
        r,g,b,a=channel(0)*alpha+r*keep,channel(1)*alpha+g*keep,channel(2)*alpha+b*keep,alpha+a*keep
        local norm=255/max(a,0.00001)
        s.palette[i]=(floor(r*norm+0.5)<<24)|(floor(g*norm+0.5)<<16)|(floor(b*norm+0.5)<<8)|floor(a*255+0.5)
    end
end

function M.draw(s,gfx,cx,cy,radius,now,motion,bass,volume,spike,lite,colors)
    if radius<=0 then return end
    local size=lite and 80 or (radius>42 and 160 or 112)
    prepare_grid(s,gfx,size)
    update_palette(s,colors)
    local body=update_surface(s,now,motion,bass,volume,spike)
    local pixel=span/size
    local image=gfx.images[image_id]
    local pixels=image.pixels
    local depths,scales=s.depth,s.scale
    for i=1,size*size do
        depths[i]=s.distance[i]-s.rim[s.sector[i]]
        scales[i]=body
    end
    -- Evaluate each droplet only in its own neighborhood, including the liquid neck.
    for _,d in ipairs(s.drops) do
        if d.r>pixel*0.35 then
            local neck=min(0.22,d.r*0.8)
            local extent=d.extent+neck+pixel
            local left=max(0,floor((d.x-extent+span/2)/pixel))
            local right=min(size-1,floor((d.x+extent+span/2)/pixel))
            local top=max(0,floor((d.y-extent+span/2)/pixel))
            local bottom=min(size-1,floor((d.y+extent+span/2)/pixel))
            for row=top,bottom do
                local dy=(row+0.5)*pixel-span/2-d.y
                for col=left,right do
                    local i=row*size+col+1
                    local dx=(col+0.5)*pixel-span/2-d.x
                    local u=(dx*d.ux+dy*d.uy)/(d.r*d.stretch)
                    local axis=max(-1,min(1,u))
                    local v=(-dx*d.uy+dy*d.ux)*d.stretch/d.r
                    v=(v-d.curve*axis*axis)/(1+d.taper*axis)
                    local drop=(sqrt(u*u+v*v)-1)*d.r
                    local old=depths[i]
                    local blend=max(0,min(1,0.5+(drop-old)/(2*neck)))
                    depths[i]=drop+(old-drop)*blend-neck*blend*(1-blend)
                    scales[i]=d.r+(scales[i]-d.r)*blend
                end
            end
        end
    end
    for i=1,size*size do
        local depth=depths[i]
        local material=1+depth/scales[i]
        local coverage=max(0,min(1,0.5-depth/pixel))
        if coverage>0 then
            local ink=s.palette[floor(max(0,min(1,material))*255)]
            pixels[i]=(ink & 0xffffff00)|floor((ink & 255)*coverage+0.5)
        else
            pixels[i]=0
        end
    end
    image.left,image.right=0,size-1
    gfx.set(1,1,1,1)
    local width=radius*span
    gfx.blit(image_id,1,0,0,0,size,size,cx-width/2,cy-width/2,width,width)
end

return M
