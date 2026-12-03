-- Bearer reconnect for 5g-watchdog: `ifdown <iface>`, wait for netifd
-- to report it down, `ifup <iface>`. With proto=modemmanager this drives
-- ModemManager through a bearer disconnect + reconnect, i.e. a fresh PDN
-- attach.
--
-- The watchdog takes the interface down, so it owns bringing it back.
-- netifd drops an interface's autostart on `ifdown`: one the watchdog
-- downed and then failed to up stays down until someone ups it by hand
-- or the router reboots. So a failing command is retried, an ifup that
-- still fails is reported for the caller to keep retrying, and a slow
-- teardown gets its ifup anyway instead of being abandoned.
--
-- `ifup` exiting 0 only means netifd queued it: the proto handler can
-- still fail. jeeves, 2026-12-03: ModemManager had lost its MBIM channel
-- (`NotOpened`), wwan ended in DISCONNECT_FAILED, ifup had exited 0, and
-- the WAN stayed down 8.5 hours. Up means netifd says up. When ifup alone
-- does not get there, `restore` restarts ModemManager, which reopens the
-- channel (that is what brought jeeves back).
--
-- Dependencies are passed in, so the sequencing is testable without
-- netifd:
--   run(cmd)        -> output, exit status (quectel.utils.run)
--   ifstatus(iface) -> netifd's status table, or nil
--   sleep(seconds), now() -> monotonic seconds, log(fmt, ...)

local M = {}

M.ATTEMPTS = 3         -- per command
M.RETRY_DELAY = 5      -- seconds between attempts
M.DOWN_TIMEOUT = 30    -- seconds to wait for the interface to go down
M.UP_TIMEOUT = 60      -- seconds to wait for it to come up after ifup
M.MM_RESTART = "/etc/init.d/modemmanager restart"
M.MM_SETTLE = 20       -- seconds for ModemManager to find the modem again
M.MM_RESTART_EVERY = 5 -- restore attempts per ModemManager restart

local function trim(s)
    return (tostring(s or ""):gsub("%s+$", ""):gsub("\n", " / "))
end

--- Run `<verb> <iface>`, again while it exits non-zero.
-- @return true once it exits 0, false after M.ATTEMPTS failures
function M.command(deps, verb, iface)
    for attempt = 1, M.ATTEMPTS do
        local out, rc = deps.run(string.format("%s %s", verb, iface))
        if rc == 0 then return true end
        deps.log("bearer_reconnect: %s %s exited %d (attempt %d/%d): %s",
                 verb, iface, rc, attempt, M.ATTEMPTS, trim(out))
        if attempt < M.ATTEMPTS then deps.sleep(M.RETRY_DELAY) end
    end
    return false
end

--- Poll netifd until the interface is up.
-- @return true, seconds waited; or false, timeout
function M.wait_up(deps, iface, timeout)
    local t0 = deps.now()
    while deps.now() - t0 < timeout do
        local s = deps.ifstatus(iface)
        if s and s.up == true then
            return true, math.floor(deps.now() - t0)
        end
        deps.sleep(1)
    end
    return false, timeout
end

--- Bring the interface up, retrying a failing ifup.
-- @return true once netifd reports it up
function M.up(deps, iface)
    if not M.command(deps, "ifup", iface) then return false end
    local up, secs = M.wait_up(deps, iface, M.UP_TIMEOUT)
    if not up then
        deps.log("bearer_reconnect: iface %s not up after %ds, though ifup exited 0",
                 iface, secs)
    end
    return up
end

--- One retry at bringing back an interface left down: ifup, and on the
-- 1st, (1+MM_RESTART_EVERY)th, ... attempt a ModemManager restart and
-- ifup again when that is not enough.
-- @param attempt 1 for the first retry of this outage
-- @return true once the interface is up
function M.restore(deps, iface, attempt)
    if M.up(deps, iface) then return true end
    if (attempt - 1) % M.MM_RESTART_EVERY ~= 0 then return false end
    deps.log("bearer_reconnect: %s still down, restarting ModemManager (retry %d)",
             iface, attempt)
    local out, rc = deps.run(M.MM_RESTART)
    if rc ~= 0 then
        deps.log("bearer_reconnect: %s exited %d: %s", M.MM_RESTART, rc, trim(out))
    end
    deps.sleep(M.MM_SETTLE)
    return M.up(deps, iface)
end

--- Poll netifd until the interface is down and settled.
-- @return true, seconds waited; or false, timeout
function M.wait_down(deps, iface, timeout)
    local t0 = deps.now()
    while deps.now() - t0 < timeout do
        local s = deps.ifstatus(iface)
        if s and s.up == false and s.pending == false then
            return true, math.floor(deps.now() - t0)
        end
        deps.sleep(1)
    end
    return false, timeout
end

--- ifdown; wait for down; ifup.
-- @return true once the interface is back up; or false and what failed:
--   "ifdown" (the interface was never taken down, nothing to restore) or
--   "ifup" (it is down and the caller has to keep trying M.restore)
function M.reconnect(deps, iface)
    deps.log("bearer_reconnect: ifdown %s", iface)
    if not M.command(deps, "ifdown", iface) then
        return false, "ifdown"
    end
    local down, secs = M.wait_down(deps, iface, M.DOWN_TIMEOUT)
    if down then
        deps.log("bearer_reconnect: iface %s down after %ds; ifup %s",
                 iface, secs, iface)
    else
        deps.log("bearer_reconnect: iface %s not down after %ds; ifup %s anyway "
                 .. "(ifdown already dropped its autostart)", iface, secs, iface)
    end
    if not M.up(deps, iface) then
        return false, "ifup"
    end
    return true
end

return M
