-- Мир игрока, засеянный снаружи (2026-11-30).
--
-- ЗАЧЕМ ЭТОТ ФАЙЛ. Клиент Forever не отдаёт имя мира НИКАКИМ способом — это
-- проверено полным инвентарём API (11 167 имён в 274 пространствах) и адресными
-- вызовами в игре:
--
--     GetRealmName()                        -> ""
--     GetNormalizedRealmName()              -> ""
--     SelectedRealmName()                   -> ""
--     GetNameAndServerNameFromGUID(guid)    -> "Wolfy Fang", ""
--     GetRealmID() / GetNativeRealmID()     -> 0 / 0
--     C_BattleNet.GetAccountInfoByGUID      -> hasRealmInfo=true, поля мира НЕТ
--     richPresence = "Forever - Обычный - Оргриммар"  (тип: Обычный = PvE)
--
-- Поэтому мир задаётся не в игре, а здесь: значение пишет
-- scripts/seed_realm.py (его вызывает refresh_datapack.sh) при недельном
-- обновлении снимка, а NearbySpy читает его при загрузке. Игроку не нужно
-- вводить команды, и мир переживает потерю базы — он лежит в отдельном аддоне,
-- а не в SavedVariables.
--
-- ФАЙЛ ГЕНЕРИРУЕТСЯ. Правки руками потеряются при следующем обновлении.

NearbySpyRealmHint = {
    -- имя мира ровно в том виде, в каком его знает снимок сайта
    realm = "CAMWOW EU5 Realm 1 PvE",
    -- откуда взято: "addons" — из SV других аддонов, "manual" — задано вручную
    source = "addons",
    -- когда засеяно
    at = "2026-11-30",
    -- какие аддоны подтвердили значение
    confirmedBy = "CatQuest, Details, Mastercraft",
}
