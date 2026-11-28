-- @noindex
-- Junki Kim's cursor particles from BirdBird_Global Sampler (JKK_Edited).
-- Preserve the leftward drift, stereo-center spread, sizes and fading;
-- use elapsed time, a bounded pool and O(1) removals instead of frame timing.
local M={}
local Engine={};Engine.__index=Engine
function M.new(limit,random)
    return setmetatable({active={},pool={},limit=limit or 512,carry=0,random=random or math.random},Engine)
end
function Engine:clear()
    for i=#self.active,1,-1 do
        self.pool[#self.pool+1]=self.active[i];self.active[i]=nil
    end
    self.carry=0
end
function Engine:step(dt,cursor,width,height,emitting,draw)
    dt=math.max(0,math.min(0.1,dt))
    if self.width~=width or self.height~=height then self:clear();self.width,self.height=width,height end
    local random=self.random
    if emitting then
        self.carry=self.carry+dt*30
        while self.carry>=1 do
            self.carry=self.carry-1
            local count=random(2,2+math.floor(height/50))
            for _=1,math.min(count,self.limit-#self.active) do
                local p=table.remove(self.pool) or {}
                p.x=cursor
                local center=random()>0.5 and height*0.25 or height*0.75
                p.y=center+(random()-0.5)*height*0.45
                p.vx=-(random()*3+1)*30
                p.vy=(random()*2-1)*30
                p.size=random(1,3)
                p.life=random(10,40)/30
                self.active[#self.active+1]=p
            end
        end
    else self.carry=0 end
    local top,bottom=math.min(8,height/2),math.max(height/2,height-8)
    for i=#self.active,1,-1 do
        local p=self.active[i]
        p.x,p.y,p.life=p.x+p.vx*dt,math.max(top,math.min(bottom,p.y+p.vy*dt)),p.life-dt
        if p.life<=0 or p.x+p.size<0 then
            self.pool[#self.pool+1]=p
            self.active[i]=self.active[#self.active];self.active[#self.active]=nil
        else
            draw(p.x,p.y,p.size,math.min(1,p.life/(35/30))*0.4)
        end
    end
end
return M
