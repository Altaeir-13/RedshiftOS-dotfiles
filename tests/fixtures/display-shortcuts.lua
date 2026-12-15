local calls = {}

hl = {
    dsp = {
        global = function(shortcut)
            return shortcut
        end,
    },
    dispatch = function(shortcut)
        table.insert(calls, { "shortcut", shortcut })
    end,
    exec_cmd = function(command)
        table.insert(calls, { "command", command })
    end,
}

local display = dofile(arg[1])

display.cycle()
assert(#calls == 2, "Super+P must interrupt search and start the projection selector")
assert(calls[1][1] == "shortcut" and calls[1][2] == "quickshell:searchToggleReleaseInterrupt",
    "Interrupt search before launching the selector so the Super release cannot steal the focus")
assert(calls[2][1] == "command" and calls[2][2]:match('redshift%-display" %-%-cycle$'))

display.safe()
assert(#calls == 3 and calls[3][1] == "command" and calls[3][2]:match('redshift%-display" %-%-safe$'))
