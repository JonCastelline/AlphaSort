--[[
AlphaSort - Alphabetical inventory sorting addon for Windower 4
]]

_addon.name = 'AlphaSort'
_addon.author = 'Frodobald'
_addon.version = '1.1'
_addon.commands = {'alphasort', 'as'}

local res = require('resources')
local packets = require('packets')
local config = require('config')

local defaults = {
    auto_sort = false,
    target_bags = {}
}

local settings = config.load(defaults)

-- Map of bag names (lowercase) to their IDs
local bag_map = {}
for id, bag in pairs(res.bags) do
    if id <= 23 then -- Include all standard bags up to Wardrobe 8
        local name = bag.en:lower():gsub('%s+', '')
        bag_map[name] = id
        
        -- Add aliases: "mogsatchel" -> "satchel"
        if name:match('^mog') then
            bag_map[name:gsub('^mog', '')] = id
        end
        
        -- Add alias: "wardrobe1" -> "wardrobe"
        if name == 'wardrobe1' or name == 'mogwardrobe1' then
            bag_map['wardrobe'] = id
        end
    end
end

-- If target_bags is empty (first load), enable satchel, sack, case by default
if not next(settings.target_bags) then
    for name, id in pairs(bag_map) do
        if name == 'satchel' or name == 'sack' or name == 'case' then
            settings.target_bags[id] = true
        end
    end
    settings:save()
end

local function log(msg)
    windower.add_to_chat(207, '[AlphaSort] ' .. msg)
end

local function item_sort_key(item)
    return ('%s\30%d'):format((item.name or 'Unknown'):lower(), item.id or 0)
end

local MOVE_DELAY = 0.6
local BATCH_SETTLE_DELAY = 1.5
local MAX_MOVE_RETRIES = 6

local function find_item_slot(bag_id, match_key, preferred_slot)
    local items = windower.ffxi.get_items(bag_id)
    if not items then
        return nil
    end

    local matches = {}
    for i = 1, items.max do
        local item = items[i]
        if item and item.id and item.id ~= 0 then
            local res_item = res.items[item.id]
            local key = ('%s\30%d'):format((res_item and res_item.en or 'Unknown'):lower(), item.id)
            if key == match_key then
                matches[#matches + 1] = {
                    slot = i,
                    count = item.count or 1,
                }
            end
        end
    end

    if #matches == 0 then
        return nil
    end

    if preferred_slot then
        table.sort(matches, function(a, b)
            return math.abs(a.slot - preferred_slot) < math.abs(b.slot - preferred_slot)
        end)
        return matches[1].slot, matches[1].count
    end

    table.sort(matches, function(a, b)
        return a.slot > b.slot
    end)
    return matches[1].slot, matches[1].count
end

-- ======================================================
-- Movement Queue
-- ======================================================
local move_queue = {}
local processing_queue = false

local function process_queue()
    if processing_queue or #move_queue == 0 then return end
    processing_queue = true
    
    coroutine.schedule(function()
        while #move_queue > 0 do
            local move = table.remove(move_queue, 1)
            if move.action == 'pause' then
                log(('Waiting %.1fs for bag state to settle.'):format(move.delay or BATCH_SETTLE_DELAY))
                coroutine.sleep(move.delay or BATCH_SETTLE_DELAY)
            else
                local resolved_from_slot = move.from_slot
                local resolved_count = move.count or 1
                local can_execute = true
                if move.match_key then
                    local live_count
                    resolved_from_slot, live_count = find_item_slot(move.from_bag, move.match_key, move.preferred_slot)
                    if not resolved_from_slot then
                        if (move.retry_count or 0) < MAX_MOVE_RETRIES then
                            move.retry_count = (move.retry_count or 0) + 1
                            log(('Unable to find %s in bag %d for queued %s move. Retrying (%d/%d).'):format(
                                move.match_key, move.from_bag or -1, move.action or 'unknown', move.retry_count, MAX_MOVE_RETRIES
                            ))
                            table.insert(move_queue, move)
                        else
                            log(('Unable to find %s in bag %d for queued %s move after %d retries.'):format(
                                move.match_key, move.from_bag or -1, move.action or 'unknown', move.retry_count or 0
                            ))
                        end
                        can_execute = false
                    else
                        resolved_count = live_count or resolved_count
                    end
                end

                if can_execute then
                    log(('Move %s %d:%d -> %d (count=%d)'):format(
                        move.action or 'move',
                        move.from_bag or -1,
                        resolved_from_slot or -1,
                        move.to_bag or -1,
                        resolved_count or 1
                    ))
                    local ok2, perr2 = pcall(function()
                        windower.ffxi.move_item(move.from_bag, move.to_bag, resolved_from_slot, resolved_count or 1)
                    end)
                    if not ok2 then
                        log('Move execution failed: ' .. tostring(perr2) .. ' for move ' .. tostring(move.from_bag) .. ':' .. tostring(resolved_from_slot) .. ' -> ' .. tostring(move.to_bag) .. '\n' .. tostring(debug.traceback()))
                    end
                end
                coroutine.sleep(MOVE_DELAY)
            end
        end
        processing_queue = false
        log('Sort complete.')
    end, 0.1)
end

-- ======================================================
-- Sorting Logic
-- ======================================================

local function is_staging_bag_name(name)
    -- Exclude inventory as a staging area if sorting another bag because of client-side autosort interference
    return name == 'satchel'
        or name == 'sack'
        or name == 'case'
        or name:match('^wardrobe%d*$')
end
 
local function get_staging_slots(excluded_bag_id)
    local bag_ids = {}
    for id, bag in pairs(res.bags) do
        if id <= 23 and id ~= excluded_bag_id then
            local name = bag.en:lower():gsub('%s+', ''):gsub('^mog', '')
            if is_staging_bag_name(name) then
                table.insert(bag_ids, id)
            end
        end
    end

    table.sort(bag_ids)

    local staging_slots = {}
    for _, bag_id in ipairs(bag_ids) do
        local bag = windower.ffxi.get_items(bag_id)
        if bag and bag.enabled and bag.max and bag.count < bag.max then
            for i = 1, bag.max do
                if not bag[i] or bag[i].id == 0 then
                    table.insert(staging_slots, { bag_id = bag_id, slot = i })
                end
            end
        end
    end

    return staging_slots
end

local function sort_bag(bag_id)
    local items = windower.ffxi.get_items(bag_id)
    if not items or not items.enabled then return end
    
    local max_slots = items.max
    local current_data = {} -- slot -> item_info
    local equipped_slots = {}
    local available_slots = {}
    local movable_items = {}
    
    for i = 1, max_slots do
        local item = items[i]
        if item and item.id ~= 0 then
            local res_item = res.items[item.id]
            local data = {
                slot = i,
                id = item.id,
                name = res_item and res_item.en or "Unknown",
                sort_key = ('%s\30%d'):format((res_item and res_item.en or "Unknown"):lower(), item.id),
                count = item.count,
                status = item.status
            }
            current_data[i] = data
            -- Status 0 is standard idle. Any non-zero status (equipped, bazaared, etc.) is locked.
            if item.status ~= 0 then
                equipped_slots[i] = true
            else
                table.insert(movable_items, data)
                table.insert(available_slots, i)
            end
        else
            table.insert(available_slots, i)
        end
    end
    
    table.sort(available_slots)
    log('Found ' .. #movable_items .. ' movable items and ' .. #available_slots .. ' available slots.')
    
    -- Sort movable items alphabetically
    table.sort(movable_items, function(a, b)
        if a.name:lower() == b.name:lower() then
            if a.id == b.id then
                return a.slot < b.slot
            end
            return a.id < b.id
        end
        return a.name:lower() < b.name:lower()
    end)
    
    -- Build current and desired sequences for available slots
    local current_sequence = {}
    for i = 1, #available_slots do
        current_sequence[i] = current_data[available_slots[i]]
    end

    local desired_sequence = {}
    for i = 1, #movable_items do
        desired_sequence[i] = movable_items[i]
    end
    for i = #movable_items + 1, #available_slots do
        desired_sequence[i] = nil
    end
    
    local already_sorted = true
    for i = 1, #available_slots do
        local cur = current_sequence[i]
        local des = desired_sequence[i]
        if (cur and not des) or (not cur and des) or (cur and des and cur.sort_key ~= des.sort_key) then
            already_sorted = false
            break
        end
    end

    if already_sorted then
        log(res.bags[bag_id].en .. ' is already sorted.')
        return
    end
    
    local function add_move(action, f_bag, f_slot, t_bag, t_slot, count, match_key)
        log(('Queueing %s %d:%d -> %d:%d (count=%d)'):format(
            action,
            f_bag or -1,
            f_slot or -1,
            t_bag or -1,
            t_slot or -1,
            count or 1
        ))
        table.insert(move_queue, {
            action = action,
            from_bag = f_bag, from_slot = f_slot,
            to_bag = t_bag, to_slot = t_slot,
            count = count,
            match_key = match_key,
            preferred_slot = f_slot,
        })
    end

    local function add_pause(delay)
        log(('Queueing pause %.1fs'):format(delay or BATCH_SETTLE_DELAY))
        table.insert(move_queue, {
            action = 'pause',
            delay = delay or BATCH_SETTLE_DELAY,
        })
    end

    local staging_slots = get_staging_slots(bag_id)
    local staging_capacity = #staging_slots
    
    -- We need at least 2 staging slots for Selection Sort swapping
    if staging_capacity < 2 then
        log('Error: Not enough staging space. Need at least 2 free slots across other bags to sort ' .. res.bags[bag_id].en .. '.')
        return
    end

    -- Identify misplaced slots
    local misplaced_indices = {}
    for i = 1, #available_slots do
        local cur = current_sequence[i]
        local des = desired_sequence[i]
        if (cur and not des) or (not cur and des) or (cur and des and cur.sort_key ~= des.sort_key) then
            table.insert(misplaced_indices, i)
        end
    end
    
    -- Misplaced items count (excluding empty slots that just need to be filled,
    -- since we only need staging slots for actual items we move out)
    local misplaced_items_count = 0
    for _, idx in ipairs(misplaced_indices) do
        if current_sequence[idx] then
            misplaced_items_count = misplaced_items_count + 1
        end
    end

    if misplaced_items_count <= staging_capacity then
        log('Planning single-batch sort for ' .. res.bags[bag_id].en .. ' using ' .. misplaced_items_count .. ' staging slots.')
        -- Single-batch sort: stage all out, then pull back in order
        local staged_items = {}
        local stage_idx = 1
        for _, idx in ipairs(misplaced_indices) do
            local item = current_sequence[idx]
            if item then
                local stage = staging_slots[stage_idx]
                stage_idx = stage_idx + 1
                add_move('put', bag_id, available_slots[idx], stage.bag_id, stage.slot, item.count, item.sort_key)
                table.insert(staged_items, {
                    item = item,
                    stage = stage
                })
            end
        end

        add_pause(BATCH_SETTLE_DELAY)

        local to_pull = {}
        for _, idx in ipairs(misplaced_indices) do
            local des = desired_sequence[idx]
            if des then
                table.insert(to_pull, des)
            end
        end
        -- Sort them alphabetically to ensure we pull them in alphabetical order
        table.sort(to_pull, function(a, b)
            if a.name:lower() == b.name:lower() then
                if a.id == b.id then
                    return a.slot < b.slot
                end
                return a.id < b.id
            end
            return a.name:lower() < b.name:lower()
        end)

        for _, des in ipairs(to_pull) do
            local found_idx = nil
            for j, staged in ipairs(staged_items) do
                if staged.item.sort_key == des.sort_key then
                    found_idx = j
                    break
                end
            end
            if found_idx then
                local staged = table.remove(staged_items, found_idx)
                add_move('get', staged.stage.bag_id, staged.stage.slot, bag_id, 0, des.count, des.sort_key)
            else
                log('Error: Could not find staged item for ' .. des.name)
            end
        end

        add_pause(BATCH_SETTLE_DELAY)
    else
        log('Planning selection sort for ' .. res.bags[bag_id].en .. ' because misplaced items (' .. misplaced_items_count .. ') exceed staging capacity (' .. staging_capacity .. ').')
        -- Selection Sort: swap items using 2 staging slots
        local simulated_sequence = {}
        for i = 1, #available_slots do
            simulated_sequence[i] = current_sequence[i]
        end

        for k = 1, #movable_items do
            local desired = desired_sequence[k]
            local current = simulated_sequence[k]
            
            if not current or current.sort_key ~= desired.sort_key then
                local m = nil
                for idx = k + 1, #available_slots do
                    local item = simulated_sequence[idx]
                    if item and item.sort_key == desired.sort_key then
                        m = idx
                        break
                    end
                end

                if m then
                    local item_k = simulated_sequence[k]
                    local item_m = simulated_sequence[m]
                    local stage1 = staging_slots[1]
                    local stage2 = staging_slots[2]

                    if item_k then
                        add_move('put', bag_id, available_slots[k], stage1.bag_id, stage1.slot, item_k.count, item_k.sort_key)
                    end
                    if item_m then
                        add_move('put', bag_id, available_slots[m], stage2.bag_id, stage2.slot, item_m.count, item_m.sort_key)
                    end

                    add_pause(BATCH_SETTLE_DELAY)

                    if item_m then
                        add_move('get', stage2.bag_id, stage2.slot, bag_id, 0, item_m.count, item_m.sort_key)
                    end
                    if item_k then
                        add_move('get', stage1.bag_id, stage1.slot, bag_id, 0, item_k.count, item_k.sort_key)
                    end

                    add_pause(BATCH_SETTLE_DELAY)

                    simulated_sequence[k] = item_m
                    simulated_sequence[m] = nil

                    if item_k then
                        local p = nil
                        for idx = k + 1, #available_slots do
                            if not simulated_sequence[idx] then
                                p = idx
                                break
                            end
                        end
                        if p then
                            simulated_sequence[p] = item_k
                        end
                    end
                end
            end
        end
    end
    
    if #move_queue > 0 then
        log('Sorting ' .. res.bags[bag_id].en .. ' (' .. #move_queue .. ' moves)...')
        process_queue()
    end
end

-- ======================================================
-- Event Handling
-- ======================================================

local last_item_time = 0
local is_waiting = false

windower.register_event('add item', function(bag_id, index, id, count)
    if not settings.auto_sort then return end
    if not settings.target_bags[bag_id] then return end
    
    last_item_time = os.time()
    if not is_waiting then
        is_waiting = true
        coroutine.schedule(function()
            while os.time() - last_item_time < 3 do
                coroutine.sleep(1)
            end
            is_waiting = false
            
            while processing_queue do
                coroutine.sleep(0.5)
            end
            
            log('Stacking items in ' .. res.bags[bag_id].en .. '...')
            windower.ffxi.stack_items(bag_id)
            coroutine.sleep(BATCH_SETTLE_DELAY)
            
            local ok, serr = xpcall(function() sort_bag(bag_id) end, function(e) log('Error sorting bag ' .. tostring(bag_id) .. ': ' .. tostring(e) .. '\n' .. debug.traceback()) end)
            if not ok then log('sort_bag failed for ' .. tostring(bag_id)) end
        end, 1)
    end
end)

-- ======================================================
-- Command Handler
-- ======================================================

local function check_autosort()
    log('Reminder: For best results, ensure in-game /autosort is OFF.')
    log('You can type "/autosort off" to disable it.')
end

windower.register_event('load', check_autosort)
windower.register_event('login', check_autosort)

local function help()
    log('Usage:')
    log('  //as sort [bag|all] - Manually sort a specific bag or all enabled bags.')
    log('  //as auto on|off    - Toggle automatic sorting.')
    log('  //as toggle <bag|all> - Toggle whether a bag is included in sorting.')
    log('  //as list           - List target bags and current auto-sort status.')
end

local function toggle_bag(name)
    if name == 'all' then
        local all_enabled = true
        for id, _ in pairs(res.bags) do
            if id <= 20 and not settings.target_bags[id] then
                all_enabled = false
                break
            end
        end

        for id, _ in pairs(res.bags) do
            if id <= 20 then
                settings.target_bags[id] = not all_enabled
            end
        end
        log('All bags ' .. (all_enabled and 'disabled' or 'enabled') .. '.')
    else
        local id = bag_map[name:lower()]
        if id then
            settings.target_bags[id] = not settings.target_bags[id]
            log(res.bags[id].en .. ' ' .. (settings.target_bags[id] and 'enabled' or 'disabled') .. '.')
        else
            log('Unknown bag: ' .. name)
        end
    end
    settings:save()
end

windower.register_event('addon command', function(command, ...)
    local args = {...}
    command = command and command:lower() or 'help'

    if command == 'sort' then
        local target = args[1] and args[1]:lower() or 'all'
        if target == 'all' then
            coroutine.schedule(function()
                for id, enabled in pairs(settings.target_bags) do
                    if enabled then
                        while processing_queue do
                            coroutine.sleep(0.5)
                        end
                        log('Stacking items in ' .. res.bags[id].en .. '...')
                        windower.ffxi.stack_items(id)
                        coroutine.sleep(BATCH_SETTLE_DELAY)
                        local ok, serr = xpcall(function() sort_bag(id) end, function(e) log('Error sorting bag ' .. tostring(id) .. ': ' .. tostring(e) .. '\n' .. debug.traceback()) end)
                        if not ok then log('sort_bag failed for ' .. tostring(id)) end
                    end
                end
            end, 0.1)
        else
            local id = bag_map[target]
            if id then
                coroutine.schedule(function()
                    while processing_queue do
                        coroutine.sleep(0.5)
                    end
                    log('Stacking items in ' .. res.bags[id].en .. '...')
                    windower.ffxi.stack_items(id)
                    coroutine.sleep(BATCH_SETTLE_DELAY)
                    local ok, serr = xpcall(function() sort_bag(id) end, function(e) log('Error sorting bag ' .. tostring(id) .. ': ' .. tostring(e) .. '\n' .. debug.traceback()) end)
                    if not ok then log('sort_bag failed for ' .. tostring(id)) end
                end, 0.1)
            else
                log('Unknown bag: ' .. target)
            end
        end
    elseif command == 'auto' then
        local val = args[1] and args[1]:lower()
        if val == 'on' then
            settings.auto_sort = true
        elseif val == 'off' then
            settings.auto_sort = false
        else
            settings.auto_sort = not settings.auto_sort
        end
        log('Auto-sort ' .. (settings.auto_sort and 'enabled' or 'disabled') .. '.')
        settings:save()
    elseif command == 'toggle' then
        if args[1] then
            toggle_bag(args[1])
        else
            log('Please specify a bag name or "all".')
        end
    elseif command == 'list' then
        log('Auto-sort: ' .. (settings.auto_sort and 'ON' or 'OFF'))
        log('Target bags:')
        for id, enabled in pairs(settings.target_bags) do
            if enabled then
                log('  - ' .. res.bags[id].en .. ' (' .. id .. ')')
            end
        end
    elseif command == 'debug' then
        local target = args[1] and args[1]:lower() or 'inventory'
        local id = bag_map[target]
        if id then
            local items = windower.ffxi.get_items(id)
            if items then
                log('Debug info for ' .. res.bags[id].en .. ':')
                for i = 1, items.max do
                    local item = items[i]
                    if item and item.id ~= 0 then
                        local res_item = res.items[item.id]
                        local name = res_item and res_item.en or "Unknown"
                        log(('Slot %d: %s (ID=%d, Status=%d, Count=%d)'):format(i, name, item.id, item.status or -1, item.count or 1))
                    end
                end
            else
                log('Could not retrieve items for ' .. target)
            end
        else
            log('Unknown bag: ' .. target)
        end
    else
        help()
    end
end)
