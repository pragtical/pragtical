-- Headless test entry point for the macOS binary running under pdlinux.
io.stdout:setvbuf("no")
io.stderr:setvbuf("no")

local test = require "core.test"
local cli = require "core.cli"
local path = assert(os.getenv("PRAGTICAL_TEST_PATH"))

local runner, err = test.run(path, {
  on_result = function(item)
    test.report_item(item, {colorize = cli.colorize})
  end,
  on_complete = function(results, run_err)
    if not results then
      io.stderr:write(tostring(run_err), "\n")
      os.exit(1, false)
    end
    test.report(results, {
      colorize = cli.colorize,
      show_items = false,
      quit_on_finish = true,
      -- pdlinux can deadlock in normal editor/Lua teardown after the suite.
      -- Only the test harness skips teardown; lifecycle tests keep their own
      -- child processes and still verify native shutdown behavior.
      quit = function(_, status) os.exit(status, false) end
    })
  end
})
if not runner then
  io.stderr:write(tostring(err), "\n")
  os.exit(1, false)
end
