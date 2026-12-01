local profile = dofile(os.getenv("CAMOUFLAGE_SHARE") .. "/dionaea_sip.lua")
local prefix = "OPTIONS sip"

core.register_converters("classify", function(data)
    local n = math.min(#data, #prefix)
    if data:sub(1, n) ~= prefix:sub(1, n) then return "pass" end
    local ending = data:find("\n", 1, true)
    if ending then return profile.decide(data:sub(1, ending)).action end
    if #data >= profile.max_prefix then return "pass" end
    return "wait"
end)

core.register_service("sip_reply", "tcp", function(applet)
    applet:send(profile.response)
end)
