local profile = dofile(os.getenv("CAMOUFLAGE_SHARE") .. "/dionaea_sip.lua")
local prefix = "OPTIONS sip"

core.register_converters("classify", function(data)
    if #data <= #prefix and prefix:sub(1, #data) == data then return "wait" end
    if data == "OPTIONS sips" then return "wait" end
    if not data:match("^OPTIONS sips?:") then return "pass" end
    local ending = data:find("\n", 1, true)
    if ending then return profile.decide(data:sub(1, ending)).action end
    -- A space ends the URI. An H starting the version already excludes SIP/2.0.
    if data:find(" H", #prefix + 1, true) then return "pass" end
    if #data >= profile.max_prefix then return "pass" end
    return "wait"
end)

core.register_service("sip_reply", "tcp", function(applet)
    applet:send(profile.response)
end)
