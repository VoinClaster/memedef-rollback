-- Meme Defense Rollback - loader. Run in the Lobby via Potassium.
-- Cache-buster: raw.githubusercontent caches ~5 min otherwise.
local URL = "https://raw.githubusercontent.com/VoinClaster/memedef-rollback/main/memedef_rb.lua?nocache=" .. tostring(math.floor(os.clock() * 1000000))
local src = game:HttpGet(URL)
if type(writefile) == "function" then pcall(writefile, "memedef_rb.lua", src) end
loadstring(src)()
