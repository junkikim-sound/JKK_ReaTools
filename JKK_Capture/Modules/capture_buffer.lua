-- @noindex
local r = reaper
local path = debug.getinfo(1, "S").source:sub(2):match("^(.*[/\\])")
local Monitor=dofile(path.."../../JKK_Shared/Modules/JKK_Monitor.lua")
local Undo = dofile(path.."../../JKK_Shared/Modules/JKK_UndoLabels.lua")
local function read(index) return r.gmem_read(Monitor.capture_offset+index) end
local function write(index,value) r.gmem_write(Monitor.capture_offset+index,value) end
local Capture = {section="JKK_Capture",bin_frames=256}
local audio_base=65536
local native_ranges=49152 -- Above all peak bins, below the PCM ring.
r.gmem_attach(Monitor.gmem)

function Capture.fast_export_available()
    return read(17)==1 and read(25)==read(0)
end

function Capture.ensure_fx(project,add)
    return Monitor.ensure(project,add~=false)
end
function Capture.snapshot()
    local epoch, rate, capacity = read(0), read(1), read(2)
    local head, heartbeat = read(3), read(5)
    local take_start, take_end = read(6), read(7)
    if epoch == 0 or rate <= 0 or capacity <= rate or epoch ~= read(0) then return end
    local span = math.min(60 * rate, capacity - rate)
    return {
        epoch = epoch, rate = rate, capacity = capacity, head = head, heartbeat = heartbeat,
        span = span, oldest = math.max(0, head - span),
        take_start = take_start, take_end = take_end, paused = read(12) ~= 0, audition = read(15),
    }
end

function Capture.peaks(state, first, last)
    local left, right = 0, 0
    local bin_frames = Capture.bin_frames
    local first_bin = math.floor(math.max(first, state.oldest) / bin_frames)
    local last_bin = math.min(math.floor(last / bin_frames), math.floor(state.head / bin_frames) - 1)
    local bins = state.capacity / bin_frames
    for bin = first_bin, last_bin do
        local slot = 32 + 2 * (bin % bins)
        left = math.max(left, read(slot))
        right = math.max(right, read(slot + 1))
    end
    return left, right
end

function Capture.pause(paused)
    write(12, paused and 1 or 0)
end

function Capture.preview(first, last)
    if first then
        write(13, first)
        write(14, last)
        write(16, math.floor(r.time_precise() * 1000000))
    else
        write(16, 0)
    end
end

local function output_path(project)
    local directory = r.GetProjectPathEx(project) .. "/JKK Capture"
    r.RecursiveCreateDirectory(directory, 0)
    local stem = directory .. "/JKK_Capture_" .. os.date("%y%m%d_%H%M%S")
    local filename, serial = stem .. ".wav", 2
    while r.file_exists(filename) or r.file_exists(filename .. ".part") do
        filename = ("%s_%02d.wav"):format(stem, serial)
        serial = serial + 1
    end
    return filename
end

-- Native JSFX exports choose their own media filename. Copy the finished WAV
-- in binary blocks and relink the take, so both export paths use our naming.
-- Keep the native file: REAPER's existing export undo point refers to it.
local function name_native_export(job, take)
    local source = r.GetMediaItemTake_Source(take)
    local original = source and r.GetMediaSourceFileName(source, "")
    if not original or original == "" then return nil,"Could not locate the exported capture file." end
    local filename = job.filename
    local temporary = filename .. ".part"
    local input,err = io.open(original,"rb")
    if not input then return nil,err end
    local output
    output,err = io.open(temporary,"wb")
    if not output then input:close();return nil,err end
    local ok=true
    while ok do
        local bytes,read_error=input:read(1024*1024)
        if not bytes then
            if read_error then ok,err=nil,read_error end
            break
        end
        ok,err=output:write(bytes)
    end
    input:close()
    local closed,close_error=output:close()
    if not ok or not closed then
        os.remove(temporary)
        return nil,err or close_error
    end
    local renamed,rename_error=os.rename(temporary,filename)
    if not renamed then os.remove(temporary);return nil,rename_error end
    local replacement=r.PCM_Source_CreateFromFile(filename)
    if not replacement then
        os.remove(filename)
        return nil,"REAPER could not open the named capture file."
    end
    r.SetMediaItemTake_Source(take,replacement)
    r.PCM_Source_Destroy(source)
    r.PCM_Source_BuildPeaks(replacement,0)
    return true
end

local function wave_header(frames, rate)
    local bytes = frames * 8
    return string.pack("<c4I4c4c4I4I2I2I4I4I2I2c4I4I4c4I4",
        "RIFF", bytes + 48, "WAVE", "fmt ", 16, 3, 2, rate, rate * 8, 8, 32,
        "fact", 4, frames, "data", bytes)
end

function Capture.begin_export(state, first, last, project, track, position, segments)
    local ranges,frames={},0
    for _,range in ipairs(segments or {{first=first,last=last}}) do
        local a=math.max(state.oldest,math.floor(range.first))
        local b=math.min(state.head,math.floor(range.last))
        if b>a then
            ranges[#ranges+1]={first=a,last=b}
            frames=frames+b-a
        end
    end
    if frames==0 then return nil, "No captured audio in that range." end
    first,last=ranges[1].first,ranges[1].last
    if Capture.fast_export_available() then
        if #ranges>16 then return nil,"Too many capture ranges." end
        if read(18)~=0 then return nil,"Another capture is being exported." end
        return {native=true,state=state,ranges=ranges,frames=frames,project=project,
            track=track,position=position,filename=output_path(project)}
    end
    local filename = output_path(project)
    local temporary = filename .. ".part"
    local file, err = io.open(temporary, "wb")
    if not file then return nil, err end
    local ok, write_error = file:write(wave_header(frames, state.rate))
    if not ok then
        file:close()
        os.remove(temporary)
        return nil, write_error
    end
    return {
        state = state, first = first, head = first, last = last, file = file,
        ranges=ranges,range_index=1,frames=frames,
        filename = filename, temporary = temporary, project = project, track = track, position = position,
    }
end

function Capture.cancel_export(job)
    if job.native then
        if job.token and read(18)==job.token then write(18,0) end
        if job.cursor and job.project==r.EnumProjects(-1)
            and r.GetCursorPositionEx(job.project)==job.position then
            r.SetEditCurPos2(job.project,job.cursor,false,false)
        end
        if job.scratch_track and r.ValidatePtr2(job.project,job.scratch_track,"MediaTrack*") then
            r.DeleteTrack(job.scratch_track)
        elseif job.created_track and r.ValidatePtr2(job.project,job.track,"MediaTrack*")
            and r.CountTrackMediaItems(job.track)==0 then r.DeleteTrack(job.track) end
        return
    end
    if job.file then
        job.file:close()
        job.file = nil
    end
    os.remove(job.temporary)
end

local function insert(job)
    local project, track = job.project, job.track
    if project ~= r.EnumProjects(-1) then
        return nil, "The active project changed."
    end
    if track and not r.ValidatePtr2(project, track, "MediaTrack*") then
        return nil, "The target track was removed."
    end
    local source = r.PCM_Source_CreateFromFile(job.filename)
    if not source then return nil, "REAPER could not open the capture." end
    r.PCM_Source_BuildPeaks(source, 0)

    r.Undo_BeginBlock2(project)
    if not track then
        local count = r.CountTracks(project)
        r.InsertTrackAtIndex(count, false)
        track = r.GetTrack(project, count)
        r.GetSetMediaTrackInfo_String(track, "P_NAME", "JKK Capture", true)
    end
    local item = r.AddMediaItemToTrack(track)
    local take = r.AddTakeToMediaItem(item)
    r.SetMediaItemTake_Source(take, source)
    r.GetSetMediaItemTakeInfo_String(take, "P_NAME", "JKK Capture", true)
    r.SetMediaItemInfo_Value(item, "D_POSITION", job.position)
    r.SetMediaItemInfo_Value(item, "D_LENGTH", job.frames / job.state.rate)
    r.SetMediaItemInfo_Value(item, "B_LOOPSRC", 0)
    r.SetMediaItemSelected(item, true)
    r.UpdateArrange()
    r.Undo_EndBlock2(project, Undo.Label("capture.insert"), -1)
    return true
end

-- Insert an already exported capture when a drag is released during copying.
function Capture.insert_export(job)
    return insert(job)
end

local function step_native_export(job)
    local function fail(message)
        Capture.cancel_export(job)
        return nil,message
    end
    if job.project~=r.EnumProjects(-1) then return fail("The active project changed.") end
    if read(0)~=job.state.epoch then return fail("The capture buffer was reset.") end
    if not job.export_only and job.track and not r.ValidatePtr2(job.project,job.track,"MediaTrack*") then
        return fail("The target track was removed.")
    end
    if not job.token then
        if read(18)~=0 then return fail("Another capture is being exported.") end
        if job.export_only then
            -- export_buffer_to_project always needs a track; a real OS file drag
            -- has no destination yet, so render onto a disposable scratch track
            -- and discard the item once the file (with REAPER-built peaks) exists.
            local count=r.CountTracks(job.project)
            r.InsertTrackAtIndex(count,false)
            job.track=r.GetTrack(job.project,count)
            r.SetMediaTrackInfo_Value(job.track,"B_SHOWINTCP",0)
            r.SetMediaTrackInfo_Value(job.track,"B_SHOWINMIXER",0)
            job.scratch_track=job.track
        elseif not job.track then
            local count=r.CountTracks(job.project)
            r.InsertTrackAtIndex(count,false)
            job.track=r.GetTrack(job.project,count)
            job.created_track=true
            r.GetSetMediaTrackInfo_String(job.track,"P_NAME","JKK Capture",true)
        end
        job.items={}
        for i=0,r.CountTrackMediaItems(job.track)-1 do
            job.items[r.GetTrackMediaItem(job.track,i)]=true
        end
        job.cursor=r.GetCursorPositionEx(job.project)
        r.SetEditCurPos2(job.project,job.position or 0,false,false)
        for i,range in ipairs(job.ranges) do
            write(native_ranges+2*(i-1),range.first)
            write(native_ranges+2*(i-1)+1,range.last)
        end
        write(21,job.state.epoch)
        write(22,#job.ranges)
        write(23,r.GetMediaTrackInfo_Value(job.track,"IP_TRACKNUMBER")-1)
        write(20,0)
        job.started=r.time_precise()
        job.token=math.max(math.floor(job.started*1000000),read(19)+1)
        write(18,job.token) -- Publish only after all arguments are ready.
        return false
    end
    if read(19)~=job.token then
        if r.time_precise()-job.started>3 then
            return fail("JKK Monitor did not respond. Reload JKK Monitor and retry.")
        end
        return false
    end
    if read(20)~=1 then return fail("That audio has left the capture buffer.") end
    local item
    for i=0,r.CountTrackMediaItems(job.track)-1 do
        local candidate=r.GetTrackMediaItem(job.track,i)
        if not job.items[candidate] then item=candidate;break end
    end
    if not item then return fail("REAPER could not insert the capture.") end
    r.SetMediaItemInfo_Value(item,"D_POSITION",job.position or 0)
    r.SetMediaItemInfo_Value(item,"D_LENGTH",job.frames/job.state.rate)
    r.SetMediaItemInfo_Value(item,"B_LOOPSRC",0)
    local take=r.GetActiveTake(item)
    if not take then return fail("REAPER could not insert the capture.") end
    local named,name_error=name_native_export(job,take)
    if not named then return fail(name_error) end
    if job.export_only then
        -- The scratch track only existed to let REAPER render and peak the file;
        -- the real OS file drag (or a scripted fallback insert) still follows.
        r.DeleteTrackMediaItem(job.project,item)
        if job.scratch_track then r.DeleteTrack(job.scratch_track); job.scratch_track=nil end
        if r.GetCursorPositionEx(job.project)==(job.position or 0) then
            r.SetEditCurPos2(job.project,job.cursor,false,false)
        end
        return true
    end
    r.GetSetMediaItemTakeInfo_String(take,"P_NAME","JKK Capture",true)
    r.SetMediaItemSelected(item,true)
    if r.GetCursorPositionEx(job.project)==job.position then
        r.SetEditCurPos2(job.project,job.cursor,false,false)
    end
    r.UpdateArrange()
    return true
end

-- Returns false while copying, true on insertion, or nil and an error.
function Capture.step_export(job)
    if job.native then return step_native_export(job) end
    local state, first = job.state, job.head
    local function still_available()
        return read(0) == state.epoch and read(4) - state.capacity <= first
    end
    local function fail(message)
        Capture.cancel_export(job)
        return nil, message
    end
    if job.project ~= r.EnumProjects(-1) then return fail("The active project changed.") end
    local deadline = r.time_precise() + 0.008
    repeat
        first = job.head
        if not still_available() then return fail("That audio has left the capture buffer.") end
        local last = math.min(job.last, first + 4096)
        local samples = {}
        for frame = first, last - 1 do
            local slot = audio_base + 2 * (frame % state.capacity)
            samples[#samples + 1] = string.pack("<ff", read(slot), read(slot + 1))
        end
        if not still_available() then return fail("That audio has left the capture buffer.") end
        local ok, err = job.file:write(table.concat(samples))
        if not ok then return fail(err) end
        job.head = last
        if job.head==job.last then
            job.range_index=job.range_index+1
            local next_range=job.ranges[job.range_index]
            if next_range then job.head,job.last=next_range.first,next_range.last end
        end
    until job.range_index>#job.ranges or r.time_precise() >= deadline
    if job.range_index<=#job.ranges then return false end

    local closed, close_error = job.file:close()
    job.file = nil
    if not closed then return fail(close_error) end
    local renamed, rename_error = os.rename(job.temporary, job.filename)
    if not renamed then return fail(rename_error) end
    if job.export_only then return true end
    local inserted, insert_error = insert(job)
    if not inserted then os.remove(job.filename) end
    return inserted, insert_error
end

return Capture
