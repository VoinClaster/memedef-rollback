-- Meme Defense Rollback - loader. Run in the Lobby via Potassium.
local URL = "https://raw.githubusercontent.com/VoinClaster/memedef-rollback/main/memedef_rb.lua"
local src = game:HttpGet(URL)
if type(writefile) == "function" then pcall(writefile, "memedef_rb.lua", src) end
loadstring(src)()
