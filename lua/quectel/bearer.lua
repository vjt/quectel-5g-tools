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
-- Dependencies are passed in, so the sequencing is testable without
-- netifd:
--   run(cmd)        -> output, exit status (quectel.utils.run)
--   ifstatus(iface) -> netifd's status table, or nil
--   sleep(seconds), now() -> monotonic seconds, log(fmt, ...)

local M = {}

M.ATTEMPTS = 3         -- per command
M.RETRY_DELAY = 5      -- seconds between attempts
M.DOWN_TIMEOUT = 30    -- seconds to wait for the interface to go down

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

--- Bring the interface up, retrying a failing ifup.
-- @return true once ifup exits 0
function M.up(deps, iface)
    return M.command(deps, "ifup", iface)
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
-- @return true; or false and the command that kept failing: "ifdown"
--   (the interface was never taken down, nothing to restore) or "ifup"
--   (the interface is down and the caller has to keep trying M.up)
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
