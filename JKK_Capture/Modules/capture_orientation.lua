-- @noindex
-- Screen-space inverse pair for a 90-degree counterclockwise waveform view.
local M={}
function M.layout(width,height)
    local vertical=height>width
    return vertical,vertical and height or width,vertical and width or height
end
function M.point(vertical,height,x,y)
    if vertical then return y,height-x end
    return x,y
end
function M.inverse(vertical,height,x,y)
    if vertical then return height-y,x end
    return x,y
end
return M
