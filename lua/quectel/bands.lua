--- Band locks through ModemManager.
--
-- The band lists live in /etc/config/quectel (quectel.modem.lte_bands,
-- nr5g_bands) and reach the modem through `mmcli --set-current-bands`,
-- never through AT. ModemManager writes the same setting AT+QNWPREFCFG
-- does (QMI NAS system selection preference over MBIM, permanent), and
-- luci-app-modemctl drives ModemManager too: with two writers, the last
-- one won and the other's view went stale.
--
-- mmcli takes the whole list at once, and one NR list for both SA and
-- NSA. So a plan keeps the 3G bands as they are (we do not manage them),
-- turns each configured list into its MM names, and fills an absent list
-- with every band of that RAT the modem supports.
--
-- Everything here is pure: the caller runs mmcli and passes its lists in.

local frequency = require("quectel.frequency")

local M = {}

--- Sentinel returned by parse_list for "all": no restriction.
M.ALL = setmetatable({}, { __tostring = function() return "all" end })

local RAT = {
    lte = { prefix = "eutran-", label = "B" },
    nr  = { prefix = "ngran-",  label = "n" },
}

local function sorted_unique(list)
    local seen, out = {}, {}
    for _, v in ipairs(list) do
        if not seen[v] then
            seen[v] = true
            table.insert(out, v)
        end
    end
    table.sort(out)
    return out
end

--- Parse a band list typed on the command line: "1,3:7 20" or "all".
-- @return sorted list of band numbers, M.ALL, or nil + error
function M.parse_list(s)
    s = (s or ""):match("^%s*(.-)%s*$")
    if s == "all" then return M.ALL end
    if s == "" then
        return nil, "empty band list (use 'all' for no restriction)"
    end
    local out = {}
    for token in s:gmatch("[^,:%s]+") do
        local n = tonumber(token)
        if not n or n ~= math.floor(n) or n < 1 then
            return nil, string.format("'%s' is not a band number", token)
        end
        table.insert(out, n)
    end
    return sorted_unique(out)
end

local function band_of(name, prefix)
    if name:sub(1, #prefix) == prefix then
        return tonumber(name:sub(#prefix + 1))
    end
    return nil
end

--- Bands of one RAT in an MM band list, as sorted numbers.
local function numbers(list, prefix)
    local out = {}
    for _, name in ipairs(list or {}) do
        local n = band_of(name, prefix)
        if n then table.insert(out, n) end
    end
    return sorted_unique(out)
end

local function contains(list, v)
    for _, x in ipairs(list) do
        if x == v then return true end
    end
    return false
end

--- The full band list to hand to mmcli.
-- @param supported MM names the modem supports (generic.supported-bands)
-- @param current MM names currently set (generic.current-bands)
-- @param lte list of LTE band numbers, or nil for every supported one
-- @param nr list of NR band numbers, or nil for every supported one
-- @return sorted list of MM names (3G, LTE, NR), or nil + error
function M.plan(supported, current, lte, nr)
    local target = {}

    -- MM loads this list once, while initialising the modem, and a reprobe
    -- that races the modem (after a SIM switch) can come up without it.
    if not supported or #supported == 0 then
        return nil, "ModemManager reports no supported bands (it did not load "
                    .. "them from the modem; restarting ModemManager reloads them)"
    end

    for _, n in ipairs(numbers(current, "utran-")) do
        table.insert(target, "utran-" .. n)
    end

    for _, rat in ipairs({ { RAT.lte, lte }, { RAT.nr, nr } }) do
        local spec, wanted = rat[1], rat[2]
        local available = numbers(supported, spec.prefix)
        if wanted == nil then
            wanted = available
        end
        for _, n in ipairs(wanted) do
            if not contains(available, n) then
                return nil, string.format(
                    "%s%d is not supported by this modem", spec.label, n)
            end
            table.insert(target, spec.prefix .. n)
        end
    end

    return target
end

--- True when two MM band lists hold the same bands, in any order.
function M.same(a, b)
    local x, y = sorted_unique(a), sorted_unique(b)
    if #x ~= #y then return false end
    for i = 1, #x do
        if x[i] ~= y[i] then return false end
    end
    return true
end

--- Refuse band lists that leave a locked cell outside them.
--
-- A cell lock is a whitelist: if none of its cells is on an allowed band
-- the modem has nothing to camp on, and a lock it cannot camp on is the
-- one it sometimes refuses to clear (+CME ERROR 904). A locked cell on a
-- band left out is a contradiction in the config even when other cells
-- remain, so every locked cell must be on an allowed band.
-- @param lte LTE band numbers, or nil for all
-- @param nr NR band numbers, or nil for all
-- @param lte_cells list of {earfcn, pci}, or nil
-- @param nr5g_cells list of {pci, arfcn, scs, band}, or nil
-- @return true, or nil + error naming the cell
function M.check_cells(lte, nr, lte_cells, nr5g_cells)
    if lte then
        for _, cell in ipairs(lte_cells or {}) do
            local _, band = frequency.earfcn_to_mhz(cell.earfcn)
            if not band then
                return nil, string.format(
                    "LTE cell %d,%d: cannot tell the band of EARFCN %d, so "
                    .. "cannot check it against the LTE band list",
                    cell.earfcn, cell.pci, cell.earfcn)
            end
            if not contains(lte, band) then
                return nil, string.format(
                    "LTE cell %d,%d is on B%d, which the LTE band list leaves "
                    .. "out: remove the cell from lte_cells first, or keep B%d",
                    cell.earfcn, cell.pci, band, band)
            end
        end
    end
    if nr then
        for _, cell in ipairs(nr5g_cells or {}) do
            if not contains(nr, cell.band) then
                return nil, string.format(
                    "5G NR cell PCI %d ARFCN %d is on n%d, which the NR band "
                    .. "list leaves out: remove the cell from nr5g_cells "
                    .. "first, or keep n%d", cell.pci, cell.arfcn, cell.band,
                    cell.band)
            end
        end
    end
    return true
end

--- The --set-current-bands argument.
function M.mm_arg(list)
    return table.concat(list, "|")
end

return M
