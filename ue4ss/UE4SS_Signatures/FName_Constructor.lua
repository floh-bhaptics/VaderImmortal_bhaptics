-- Tells UE4SS 3.0.1 where to find FName::FName(wchar_t*) in Vader Immortal.
-- Its own scan finds several candidates, gives up with "PS scan timed out" and loads no mods.
-- This looks for the engine code that creates one of the names below and follows its call.

local Names = { "CharacterMesh0", "CollisionComponent0", "CollisionCylinder", "MeshComponent0", "MovementComponent0" }

function Register()
    return "41 B8 01 00 00 00 48 8D 15 ?? ?? ?? ?? 48 8D 0D ?? ?? ?? ?? E9 ?? ?? ?? ??"
end

local function Follow(Address)
    local Offset = DerefToInt32(Address)
    return Offset and Address + 4 + Offset
end

local function IsString(Address, Text)
    for i = 1, #Text, 2 do
        local Expected = Text:byte(i) | ((Text:byte(i + 1) or 0) << 16)
        if DerefToInt32(Address + (i - 1) * 2) ~= Expected then return false end
    end
    return true
end

function OnMatchFound(MatchAddress)
    local String = Follow(MatchAddress + 9)
    if not String then return 0 end
    for _, Name in ipairs(Names) do
        if IsString(String, Name) then return Follow(MatchAddress + 21) end
    end
    return 0
end