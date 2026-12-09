--- Safety net for a cell lock that is applied automatically at boot.
--
-- An LTE cell lock pins the modem to a whitelist of cells. That is the
-- only thing that reliably keeps this device on an EN-DC-capable anchor
-- (see the 2026-09-04 entry in nr-availability-journal.md), but it
-- carries a failure mode with teeth: if every locked cell becomes
-- unreachable, the modem has nowhere to reselect to and there is no
-- service at all. Not degraded — none.
--
-- That happened. A lock onto a single cell held for 21 minutes, the
-- cell went away, and the WAN was down for ~14 minutes; the AT port was
-- mute by then, so the lock could not even be cleared by hand. What
-- saved it was that cell locks do not survive a reboot.
--
-- Re-applying the lock at boot — which is the point of this module's
-- caller — takes that away. A lock that comes back every boot is a lock
-- a reboot cannot clear. So the escape hatch has to be replaced, and
-- replaced with something better than "be physically present and know
-- to reboot": after applying, watch for service, and if it does not
-- appear within the window, drop the lock and let the modem roam free.
-- Unattended, and faster than a person would manage.
--
-- The rule is deliberately one-sided. It asks only "did this lock
-- strand us", never "is the link healthy" — that is the watchdog's job.
-- Service observed even once means the lock did not strand us, and the
-- guard stays out of the way for the rest of the boot.

local M = {}

--- Is there service on the bearer interface?
-- @param ifstatus decoded `ifstatus <iface>` output, or nil if it could
--   not be read
-- @return true only when the interface is demonstrably up
function M.service_ok(ifstatus)
    -- nil means we could not tell. That is not evidence the lock broke
    -- anything, and rolling back on a failed shell-out would drop
    -- perfectly good locks.
    if type(ifstatus) ~= "table" then return false end
    return ifstatus.up == true
end

--- Should the cell lock be rolled back?
-- @param s table:
--   elapsed        seconds since the lock was applied
--   verify_seconds how long to wait for service (0 disables the guard)
--   service_seen   whether service has been observed at any point since
-- @return true when the lock should be cleared
function M.should_rollback(s)
    if not s.verify_seconds or s.verify_seconds <= 0 then
        -- Verification switched off: keep the lock whatever happens.
        return false
    end
    if s.service_seen then
        -- The lock did not strand us. Anything that goes wrong later is
        -- a different problem with a different owner.
        return false
    end
    return (s.elapsed or 0) >= s.verify_seconds
end

--- Is this a cell the modem can actually be locked to?
--
-- Locking to PCI 999 on 2026-09-04 did not fail loudly: the modem took
-- the command, stored something that read back as "EARFCN 0 PCI 0",
-- stranded the radio with nothing to camp on, and then refused
-- `AT+QNWLOCK="common/4g",0` with +CME ERROR 904 — so the rollback
-- could not undo it either and only a reboot cleared it. Range-check
-- before the value reaches the modem; an obviously wrong entry should
-- be a config error, not an outage.
--
-- LTE PCI is 0..503 (168 groups x 3). EARFCN is 0..262143, though real
-- deployments sit far below that.
-- @return true when the cell is usable, false otherwise
function M.valid_cell(c)
    if type(c) ~= "table" then return false end
    local e, p = c.earfcn, c.pci
    if type(e) ~= "number" or type(p) ~= "number" then return false end
    if e < 0 or e > 262143 then return false end
    if p < 0 or p > 503 then return false end
    return true
end

--- Validate a whole cell list.
-- @return true, or false plus the first offending entry
function M.validate_cells(cells)
    for _, c in ipairs(cells or {}) do
        if not M.valid_cell(c) then return false, c end
    end
    return true
end

--- Should the boot-time apply be skipped?
--
-- The rollback cannot always undo a bad lock: if the radio is far
-- enough gone the clear command is rejected outright, and only a reboot
-- drops the lock. Re-applying the same list on the next boot would then
-- be a loop — apply, strand, reboot, apply. So a failed lock records
-- the list that failed, and that exact list is not tried again.
--
-- Editing the list counts as new intent and clears the block, which
-- also gives the operator an obvious way out: change the config.
-- @param marker contents of the failure marker, or nil when absent
-- @param current the signature of what is about to be applied, see
--   lock_signature
-- @return true when the apply should be skipped
function M.should_skip_boot_apply(marker, current)
    if type(marker) ~= "string" then return false end
    local function norm(x)
        return (tostring(x or ""):gsub("%s+", " "):gsub("^ ", ""):gsub(" $", ""))
    end
    local m = norm(marker)
    if m == "" then return false end
    return m == norm(current)
end

--- What a failed lock records in the marker, and what the next apply
--- compares it with: the operator of the SIM in use and the cell list.
--
-- The locks in UCI are the modem's, not a SIM's, so a dual-SIM router
-- applies the same list whichever SIM is in use. A list that strands a
-- SIM on another operator says nothing about the first one: recording
-- the list alone blocked it on both. With the operator in the signature
-- a failure blocks that list on that operator only. A marker written
-- without it (up to 1.11.x) never matches, so the first boot after the
-- upgrade tries the list once more.
-- @param operator MCC+MNC of the SIM in use, or nil when unreadable
-- @param lte_cells list of {earfcn, pci}, or nil
-- @param nr_cells list of {pci, arfcn, scs, band}, or nil
-- @return string, e.g. "operator=22201 lte=275,34;1350,157", with
--   " nr=920,648768,15,78" when an NR lock is configured
function M.lock_signature(operator, lte_cells, nr_cells)
    local parts = { "operator=" .. (operator or "unknown") }
    local lte, nr = {}, {}
    for _, c in ipairs(lte_cells or {}) do
        table.insert(lte, string.format("%d,%d", c.earfcn, c.pci))
    end
    for _, c in ipairs(nr_cells or {}) do
        table.insert(nr, string.format("%d,%d,%d,%d", c.pci, c.arfcn, c.scs, c.band))
    end
    if #lte > 0 then table.insert(parts, "lte=" .. table.concat(lte, ";")) end
    if #nr > 0 then table.insert(parts, "nr=" .. table.concat(nr, ";")) end
    return table.concat(parts, " ")
end

--- Which cell locks a verify must watch, and clear if no service comes.
--
-- An NR lock strands the modem as surely as an LTE one, but only LTE was
-- verified, and the rollback cleared only LTE: an NR-only lock was never
-- checked, and with both set the rollback left the NR one in force.
-- Every configured lock is guarded as soon as one of them is, or may be,
-- in force: rolling back only part of what was applied can leave the
-- part that strands the modem.
-- @param locks list of { type = "common/4g" | "common/5g", cells = list,
--   ok = applied, maybe = written but not confirmed (port mute) }
-- @return list of lock types to clear on rollback; empty = no verify
function M.locks_to_guard(locks)
    local configured, in_force = {}, false
    for _, l in ipairs(locks or {}) do
        if l.cells and #l.cells > 0 then
            table.insert(configured, l.type)
            if l.ok or l.maybe then in_force = true end
        end
    end
    return in_force and configured or {}
end

--- Is the configured cell lock for the SIM in use?
--
-- A cell lock names cells of one operator's network. On a dual-SIM
-- router with SIMs on two operators, the other SIM finds none of them:
-- applied there, the lock strands it until the rollback clears it. So a
-- lock is bound to the operator it was verified on
-- (quectel.modem.cell_lock_operator) and applied only on that one.
-- Bands are not bound: the modem keeps them across a SIM switch anyway.
-- @param bound cell_lock_operator (MCC+MNC), or nil/"" when unset
-- @param sim MCC+MNC of the SIM in use, or nil when unreadable
-- @return "apply" (bound to this operator), "unbound" (nothing recorded
--   yet: apply, and record the operator once verified), "other" (bound
--   to another operator: no cell lock on this SIM) or "unknown" (bound,
--   but the SIM's operator cannot be read: leave the locks as they are)
function M.cell_lock_for_sim(bound, sim)
    if bound == nil or bound == "" then return "unbound" end
    if sim == nil then return "unknown" end
    if bound == sim then return "apply" end
    return "other"
end

local function same_cells(a, b, key)
    if #a ~= #b then return false end
    local set = {}
    for _, c in ipairs(a) do set[key(c)] = true end
    for _, c in ipairs(b) do
        if not set[key(c)] then return false end
    end
    return true
end

--- Make a cell lock match `wanted`, confirming it by reading it back.
--
-- The reply to AT+QNWLOCK is not proof either way. On jeeves-r15's first
-- boot the command went out while ModemManager was cycling the modem
-- after a band change: the modem applied the lock, but answered after
-- the 2s timeout, and the next read took those late replies for its own.
-- So what decides is the lock read back, and a write that reads back
-- wrong is retried.
--
-- The write itself makes the modem reselect, and a searching modem's AT
-- port is mute, for up to a couple of minutes. So after a write the port
-- is waited for (up to read_wait), never written into again while mute:
-- every write restarts the search. On 2026-12-01, after a SIM switch,
-- three writes into a mute port meant three reselections, and the lock
-- had been in force since the first.
-- @param ops table: read() -> list of cells or nil (port mute),
--   write(cells) -> ignored, sleep(seconds); ops.sleep is also where a
--   caller releases the port between reads
-- @param wanted list of cells; empty clears the lock
-- @param opts table: key(cell) -> string (required), attempts (3),
--   pause seconds between reads (5), read_wait seconds to wait for the
--   port after a write (120)
-- @return "unchanged" | "applied", or nil + error + state: "unknown"
--   (the port never answered: the lock may well be in force) or
--   "refused" (it answered, with another lock, after every attempt)
function M.apply_cell_lock(ops, wanted, opts)
    local attempts = opts.attempts or 3
    local pause = opts.pause or 5
    local read_wait = opts.read_wait or 120

    local have = ops.read()
    if have and same_cells(have, wanted, opts.key) then
        return "unchanged"
    end
    for _ = 1, attempts do
        ops.write(wanted)
        have = nil
        local waited = 0
        while not have and waited < read_wait do
            ops.sleep(pause)
            waited = waited + pause
            have = ops.read()
        end
        if not have then
            return nil, string.format("could not read the lock back: AT port mute for "
                                      .. "%ds after writing it; it may or may not be in force",
                                      read_wait), "unknown"
        end
        if same_cells(have, wanted, opts.key) then
            return "applied"
        end
    end
    return nil, string.format("not in force after %d attempts", attempts), "refused"
end

--- After a band change, wait for the modem's reconnect to run its course.
--
-- A band change makes the modem re-register; the bearer drops, and
-- netifd's modemmanager proto disables and re-enables the modem. AT
-- commands sent meanwhile get late or no replies. Wait for the drop, then
-- for "connected" again. No drop within drop_polls means there is none.
-- @param get_state function() -> ModemManager state string (or nil)
-- @param sleep function(seconds)
-- @param opts table: drop_polls (10), return_polls (90), step seconds (1)
-- @return true + "no drop" | "reconnected", or false + reason
function M.wait_reconnect(get_state, sleep, opts)
    opts = opts or {}
    local step = opts.step or 1
    local dropped = false
    for _ = 1, opts.drop_polls or 10 do
        if get_state() ~= "connected" then
            dropped = true
            break
        end
        sleep(step)
    end
    if not dropped then return true, "no drop" end
    for _ = 1, opts.return_polls or 90 do
        if get_state() == "connected" then return true, "reconnected" end
        sleep(step)
    end
    return false, "not connected again after the band change"
end

return M
