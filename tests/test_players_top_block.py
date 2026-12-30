#!/usr/bin/env python3
"""Верхний блок вкладки «Игроки»: карточки метрик на всю ширину и сверху.

Замечание владельца 08.12.2026: «блоки Обнаружено / Активных / Фракции растяни по
длине окна, сделай крупнее и чтобы сверху был — сейчас лишние отступы от верха».

Причина была в вписанных числах: карточки строились с x = 16/232/448 шириной
208/208/236 (всего 684 px из 876), высотой 55 и с отступом 52 px сверху. Теперь
ширина считается от родителя (страница), а вся цепочка ниже — графика, панель
классов, тулбар, шапка таблицы, список — идёт от низа карточек, а не от магических
Y.

Проверяется на настоящем коде раскладки:
  * три карточки вместе занимают ширину страницы (минус поля и зазоры);
  * блок начинается у верхней кромки, а не через полсотни пикселей;
  * карточки выше прежних 55 px, значение крупнее (шрифт 22);
  * элементы ниже не налезают на карточки и идут по порядку.

Run: python tests/test_players_top_block.py
"""
from pathlib import Path
import unittest

from lupa.lua51 import LuaRuntime

SOURCE = Path(__file__).resolve().parents[1] / "NearbySpy.lua"
SRC = SOURCE.read_text(encoding="utf-8")


def layout_block() -> str:
    """TacticalPanel + TacticalMetric + NspBuildPlayersContent — настоящий код."""
    panel_start = SRC.index("local function TacticalPanel(parent)")
    panel_end = SRC.index("\nend\n", panel_start) + len("\nend\n")
    panel = SRC[panel_start:panel_end]
    start = SRC.index("local function TacticalMetric(parent, x, y, width, height, label)")
    end = SRC.index("local function NspBuildPlayersContent(parent)", start)
    metric = SRC[start:end]
    b_start = end
    b_end = SRC.index("\nend\n", b_start) + len("\nend\n")
    return panel + metric + SRC[b_start:b_end]


PRELUDE = r"""
NSP_CONST = {
    WIN_W = 880, WIN_H = 800, CHART_W = 572, CHART_STEP = 9.2, CHART_BARS = 60,
    CLASSES_X = 596, CLASSES_W = 268, CLASS_BARS = 3, ROW_COL_W = 250,
    TOOLBAR_W = 848, LIST_W = 812, FILTER_X0 = 4, FILTER_W = 152, FILTER_STEP = 155,
    COUNT_X = 8, COL_NAME_X = 48, COL_PROF_X = 228, COL_ZONE_X = 402, COL_SEEN_X = 674,
    COL_SEEN_W = 132, COL_ZONE_W = 268,
    COL_CLASS_ICON = 20, COL_CLASS_X = 5, COL_FACTION_X = 28, COL_FACTION_W = 16,
}
L = function(k) return "L:" .. tostring(k) end
function ApplyFont() end
function FontObjectFor() return nil end
function NspFoldCase(s) return s end
function NspTacticalScrollBy() end
C_Timer = { After = function() end }

-- Фабрика фреймов: запоминает точки и размеры, чтобы проверять геометрию.
MADE = {}
function framePool(kind)
    local f = { kind = kind or "Frame", points = {}, scripts = {} }
    function f:SetSize(w, h) self.w, self.h = w, h end
    function f:SetWidth(w) self.w = w end
    function f:SetHeight(h) self.h = h end
    function f:GetWidth() return self.w or 0 end
    function f:GetHeight() return self.h or 0 end
    function f:SetPoint(...) self.points[#self.points + 1] = { ... } end
    function f:ClearAllPoints() self.points = {} end
    function f:SetAllPoints() end
    function f:SetText(t) self.text = tostring(t) end
    function f:SetTextColor() end
    function f:SetJustifyH() end
    function f:SetShadowOffset() end
    function f:SetShadowColor() end
    function f:SetScript(ev, fn) self.scripts[ev] = fn end
    function f:SetAutoFocus() end
    function f:SetTextInsets() end
    function f:SetFontObject() end
    function f:SetColorTexture() end
    function f:SetTexture() end
    function f:SetScrollChild(child) self.scrollChild = child end
    function f:GetVerticalScroll() return 0 end
    function f:CreateTexture()
        local t = framePool("Texture")
        self.textures = self.textures or {}
        self.textures[#self.textures + 1] = t
        return t
    end
    function f:Show() end
    function f:Hide() end
    MADE[#MADE + 1] = f
    return f
end
function CreateFrame(kind, name, parent, tpl) return framePool(kind) end
function NewText(parent, size, r, g, b)
    local t = framePool("FontString")
    t.size = size
    return t
end
tactical = { rows = {}, bars = {}, classes = {}, filters = {}, filter = "all", search = "" }
function TacticalFilter(parent, key, x)
    local b = framePool("Button")
    b:SetPoint("LEFT", parent, "LEFT", x, 0)
    tactical.filters[key] = b
end

"""


class PlayersTopBlockTests(unittest.TestCase):
    def build(self, page_w=876, page_h=817):
        lua = LuaRuntime(unpack_returned_tuples=True)
        # срез заканчивается local-функцией: наружу отдаём алиасом в том же чанке
        lua.execute(PRELUDE + "\n" + layout_block() + "\nBUILD = NspBuildPlayersContent\n")
        lua.execute(f"""
PAGE = framePool("Frame")
PAGE:SetSize({page_w}, {page_h})
BUILD(PAGE)
""")
        return lua, lua.globals()

    def test_three_cards_fill_the_page_width(self):
        lua, g = self.build(876, 817)
        widths = [float(lua.eval(f"tactical.{k}.w")) for k in ("total", "fresh", "factions")]
        xs = [float(lua.eval(f"tactical.{k}.points[1][2]")) for k in ("total", "fresh", "factions")]
        # остаток от деления на три отдаётся третьей карточке, иначе ряд кончается
        # на 1-2 px раньше правого поля
        self.assertLessEqual(max(widths) - min(widths), 2,
                             f"карточки заметно разной ширины: {widths}")
        left = xs[0]
        right = xs[-1] + widths[-1]
        self.assertLessEqual(left, 16.5, f"блок не прижат к левому полю: {left}")
        self.assertGreaterEqual(right, 876 - 16 - 4,
                                f"блок не растянут до правого поля: {right} из 876")
        # зазоры одинаковые, карточки не наезжают друг на друга
        self.assertGreaterEqual(xs[1], xs[0] + widths[0] + 6, "нет зазора между карточками")

    def test_side_paddings_left_2_blocks_7_list_24(self):
        """Поля страницы: слева 6, у блоков справа 7, у списка справа 24.

        Разные правые поля — просьба владельца 08.12.2026: список читается как
        таблица, ему нужен воздух у полосы прокрутки, а верхним блокам — нет.
        """
        lua, g = self.build(876, 817)
        xs = [float(lua.eval(f"tactical.{k}.points[1][2]"))
              for k in ("total", "fresh", "factions")]
        last_w = float(lua.eval("tactical.factions.w"))
        self.assertEqual(xs[0], 2, f"левое поле не 2 px: {xs[0]}")
        self.assertEqual(xs[-1] + last_w, 876 - 7,
                         "правый край карточек не на поле 7 px")
        lua.execute("""
SF = nil
for i = 1, #MADE do
    local f = MADE[i]
    if f.kind == "ScrollFrame" then SF = f end
end
""")
        self.assertEqual(float(lua.eval("SF.points[1][2]")), 2,
                         "левое поле списка не 2 px")
        self.assertEqual(float(lua.eval("SF.points[2][2]")), -24,
                         "правое поле списка не 24 px")

    def test_block_sits_at_the_top_of_the_page(self):
        """Верхнее поле — 7 px (владелец: «а сверху сколько? увеличь на 1px»)."""
        lua, g = self.build(876, 817)
        ys = [float(lua.eval(f"tactical.{k}.points[1][3]")) for k in ("total", "fresh", "factions")]
        for y in ys:
            self.assertEqual(y, -7, f"верхнее поле блока не 7 px: {y}")

    def test_cards_are_bigger_than_before(self):
        lua, g = self.build(876, 817)
        h = float(lua.eval("tactical.total.h"))
        self.assertGreater(h, 55, f"карточки не стали выше: {h}")
        font = float(lua.eval("tactical.total.value.size"))
        self.assertGreaterEqual(font, 20, f"значение не крупнее: {font}")

    def test_elements_below_start_under_the_cards(self):
        # График/классы не налезают на карточки: верх графика ниже их низа
        lua, g = self.build(876, 817)
        card_bottom = float(lua.eval("tactical.total.points[1][3]")) - float(
            lua.eval("tactical.total.h"))
        # в раскладке ниже используется chartTop = topY - cardH - 10
        self.assertAlmostEqual(card_bottom, -80, delta=1,
                               msg="низ карточек не там, где ожидает цепочка ниже")
        self.assertIsNotNone(g.tactical.chartLabel)


    def test_the_list_matches_the_cards_side_insets(self):
        """Список стоит по тем же полям, что верхние карточки (08.12.2026).

        Было: строки 812 px, тулбар 848, правый отступ у списка 32 — список
        выглядел уже карточек и с дыркой справа.
        """
        lua, g = self.build(876, 817)
        lua.execute("""
SF = nil
for i = 1, #MADE do
    local f = MADE[i]
    if f.kind == "ScrollFrame" then SF = f end
end
""")
        self.assertIsNotNone(g.SF, "список не построен")
        card_x = float(lua.eval("tactical.total.points[1][2]"))
        left = float(lua.eval("SF.points[1][2]"))
        right = float(lua.eval("SF.points[2][2]"))
        self.assertEqual(left, card_x, "левый отступ списка не как у карточек")
        self.assertEqual(right, -24, "правый отступ списка не 24 px")
        # ширина строки: страница минус левое поле 2, правое 24 и жёлоб 22
        self.assertEqual(float(lua.eval("tactical.listW")), 876 - 2 - 24 - 22,
                         "строка не тянется по ширине страницы")
        # «Контакт» прижат к правому краю строки
        seen_x = float(lua.eval("tactical.seenX"))
        self.assertAlmostEqual(seen_x + 132, float(lua.eval("tactical.listW")) - 8, delta=1,
                               msg="колонка контакта не прижата к правому краю")

    def test_tab_strip_aligns_with_the_top_blocks(self):
        """Плашка табов тянется до правого поля верхних блоков (7 px).

        10.12.2026: табы стояли по полю списка (24 px, там живёт полоса
        прокрутки), и правый край не совпадал с блоками. Сам список оставлен —
        если растянуть и его, полоса прокрутки вылезает за блоки.
        """
        lua, g = self.build(876, 817)
        lua.execute("""
TOOLBAR = nil
for i = 1, #MADE do
    local f = MADE[i]
    if f.kind == "Frame" and f.h == 31 then TOOLBAR = f end
end
""")
        self.assertIsNotNone(g.TOOLBAR, "плашка табов не найдена")
        left = float(lua.eval("TOOLBAR.points[1][2]"))
        width = float(lua.eval("TOOLBAR.w"))
        self.assertEqual(left, 2, "левое поле плашки не 2 px")
        self.assertEqual(left + width, 876 - 7,
                         "правый край плашки не на поле верхних блоков (7 px)")
        # список по-прежнему с полем 24 px
        lua.execute("""
SF = nil
for i = 1, #MADE do
    local f = MADE[i]
    if f.kind == "ScrollFrame" then SF = f end
end
""")
        self.assertEqual(float(lua.eval("SF.points[2][2]")), -24,
                         "поле списка изменилось — полоса прокрутки вылезет за блоки")

    def test_cards_have_a_border_instead_of_a_left_stripe(self):
        """Окантовка по кругу вместо акцентной полосы слева (08.12.2026)."""
        lua, g = self.build(876, 817)
        card = g.tactical.total
        n = int(lua.eval("function(f) return #f.textures end")(card))
        self.assertGreaterEqual(n, 5, f"у карточки нет окантовки: {n} текстур")
        # сигнатура старой полосы — текстура шириной 2 px у левого края
        for i in range(1, n + 1):
            tex = lua.eval("function(f, i) return f.textures[i] end")(card, i)
            w = tex.w
            self.assertNotEqual(w, 2, "вернулась акцентная полоса 2 px слева")
        # контур: четыре линии толщиной 1
        thin = 0
        for i in range(1, n + 1):
            tex = lua.eval("function(f, i) return f.textures[i] end")(card, i)
            if float(tex.w or 1) == 1:
                thin += 1
        self.assertGreaterEqual(thin, 3, f"контур нарисован не по всем сторонам: {thin}")

    def test_card_has_a_rule_under_the_label(self):
        lua, g = self.build(876, 817)
        self.assertIsNotNone(lua.eval("tactical.total.rule"),
                             "под подписью карточки нет разделителя")


    def test_chart_and_cap_card_fill_two_cards(self):
        """График 1-59 + карточка «на капе» вместе = ширина двух карточек."""
        lua, g = self.build(876, 817)
        card = float(lua.eval("tactical.total.w"))
        chart = float(lua.eval("tactical.chartW"))
        cap = float(lua.eval("tactical.capW"))
        self.assertAlmostEqual(chart + 8 + cap, card * 2 + 8, delta=1,
                               msg=f"график {chart} + кап {cap} не равны двум карточкам {card}")
        self.assertLess(chart, card * 2 - 100,
                        "график не сжат под карточку «на капе»")

    def test_cap_card_sits_right_of_the_chart(self):
        """Карточка «на капе» — справа от графика, между ним и классами."""
        lua, g = self.build(876, 817)
        x0 = float(lua.eval("tactical.total.points[1][2]"))
        chart = float(lua.eval("tactical.chartW"))
        cap = float(lua.eval("tactical.capW"))
        cap_x = float(lua.eval("tactical.capX"))
        classes_x = float(lua.eval("tactical.classesX"))
        self.assertGreaterEqual(cap_x, x0 + chart + 6, "кап налезает на график")
        self.assertLessEqual(cap_x + cap, classes_x - 6, "кап налезает на классы")
        # тот же верх, что у графика и панели классов
        chart_y = float(lua.eval("tactical.cap.points[1][3]"))
        self.assertEqual(chart_y, -91, f"верх карточки кап не на ряду 2: {chart_y}")

    def test_cap_class_columns_use_the_free_height(self):
        """Столбики классов занимают высоту карточки до строки с числом."""
        lua, g = self.build(876, 817)
        col_h = float(lua.eval("function(c) return c.h end")(g.tactical.capCols[1]))
        top = 3 + col_h
        self.assertGreaterEqual(col_h, 60, "столбики классов всё ещё низкие")
        self.assertLessEqual(top, 76, "столбики залезают на строку с числом")

    def test_cap_card_has_count_share_and_nine_class_columns(self):
        lua, g = self.build(876, 817)
        self.assertIsNotNone(g.tactical.capCount)
        self.assertIsNotNone(g.tactical.capShare)
        self.assertIsNotNone(g.tactical.capLabel,
                             "нет правого «ур. 60» в карточке капа")
        self.assertIsNotNone(g.tactical.capTip,
                             "нет подсказки с полной формулировкой доли")
        self.assertEqual(int(lua.eval("#tactical.capCols")), 9,
                         "столбиков классов должно быть 9")
        # столбики не вылезают за карточку
        cap_x = float(lua.eval("tactical.capX"))
        cap_w = float(lua.eval("tactical.capW"))
        right = float(lua.eval(
            "function(c) return c.points[1][2] + c.w end")(g.tactical.capCols[9]))
        self.assertLessEqual(cap_x + right, cap_x + cap_w - 4,
                             f"последний столбик классов вылез за карточку: {right} из {cap_w}")

    def test_classes_block_matches_the_third_card(self):
        """Панель классов — ровно под карточкой «Фракции» и её шириной."""
        lua, g = self.build(876, 817)
        card = float(lua.eval("tactical.factions.w"))
        card_x = float(lua.eval("tactical.factions.points[1][2]"))
        self.assertAlmostEqual(float(lua.eval("tactical.classesW")), card, delta=1,
                               msg="панель классов не совпадает по ширине с карточкой")
        self.assertAlmostEqual(float(lua.eval("tactical.classesX")), card_x, delta=1,
                               msg="панель классов начинается не под карточкой «Фракции»")

    def test_chart_bars_fill_the_new_width(self):
        """Столбцы 1-59 заполняют панель, а 60-го столбца на графике нет."""
        lua, g = self.build(876, 817)
        chart = float(lua.eval("tactical.chartW"))
        last = lua.eval("tactical.bars[59]")
        self.assertIsNone(lua.eval("tactical.bars[60]"),
                          "60-й столбец остался на графике")
        left = float(lua.eval("function(b) return b.points[1][2] end")(last))
        right = left + float(lua.eval("function(b) return b.w end")(last))
        self.assertLessEqual(right, chart, f"столбцы вылезают за панель: {right} > {chart}")
        self.assertLessEqual(chart - right, 20,
                             f"справа пустует {chart - right:.0f}px — шаг занижен")

    def test_second_row_does_not_overlap(self):
        """График, кап и классы не налезают друг на друга."""
        lua, g = self.build(876, 817)
        # поле берём у карточек, а не литералом: оно одно на всю страницу
        card_x = float(lua.eval("tactical.total.points[1][2]"))
        cap_right = float(lua.eval("tactical.capX")) + float(lua.eval("tactical.capW"))
        classes_x = float(lua.eval("tactical.classesX"))
        self.assertGreaterEqual(classes_x, cap_right,
                                "панель классов налезает на карточку кап")
        right = classes_x + float(lua.eval("tactical.classesW"))
        # правый край второго ряда совпадает с правым краем карточек (поле 7 px)
        self.assertEqual(right, 876 - 7,
                         f"второй ряд не доходит до поля блоков: {right}")

    def test_narrow_page_keeps_cards_inside(self):
        lua, g = self.build(620, 600)
        widths = [float(lua.eval(f"tactical.{k}.w")) for k in ("total", "fresh", "factions")]
        xs = [float(lua.eval(f"tactical.{k}.points[1][2]")) for k in ("total", "fresh", "factions")]
        right = xs[-1] + widths[-1]
        self.assertLessEqual(right, 620, f"на узкой странице блок вылезает: {right}")


if __name__ == "__main__":
    unittest.main()
