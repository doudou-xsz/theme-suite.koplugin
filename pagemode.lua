--[[
pagemode.lua — read-only heuristic probe for "image/comic book vs. text book".

IMPORTANT DESIGN NOTE
=====================
KOReader does NOT expose a "comic book" flag. EPUB comics and EPUBs with
illustrations are both reflowable crengine documents: getDocumentFormat()
says "EPUB", getDocumentProps() only carries title/author/language metadata.
So there is no reliable runtime way to tell them apart.

This module therefore is a SOFT probe: it reads EPUB metadata via
CreDocument:getDocumentFileContent() and returns a score plus a human-readable
reason. It is used ONLY when the user explicitly enables the "auto" page mode,
and its result can always be overridden by choosing "text" or "comic" manually.
Cost: 3 small reads (container.xml, OPF, first spine XHTML), cached per doc.
]]

local PageMode = {}

local function readInside(doc, path)
    if not path or path == "" then return nil end
    local ok, content = pcall(doc.getDocumentFileContent, doc, path)
    if ok and type(content) == "string" and content ~= "" then
        return content
    end
    return nil
end

local function lower(s)
    return (s or ""):lower()
end

local function countImages(html)
    local n = 0
    for _ in html:gmatch("<[iI][mM][gG]") do n = n + 1 end
    for _ in html:gmatch("<[iI][mM][aA][gG][eE]") do n = n + 1 end
    for _ in html:gmatch("<[sS][vV][gG]") do n = n + 1 end
    return n
end

-- Rough visible-text length (bytes is fine; CJK just counts 3x, which only
-- makes "almost no text" stricter, exactly what we want here).
local function textLength(html)
    local body = html:match("<[bB][oO][dD][yY][^>]*>(.-)</[bB][oO][dD][yY]>") or html
    local text = body:gsub("<[^>]+>", "")
                     :gsub("<!%-%-.-%-%->", "")
                     :gsub("&[%a#]+;", "")
                     :gsub("%s+", "")
    return #text
end

-- doc: CreDocument-like object with getDocumentFileContent
-- returns { comic = bool, score = number, reason = string }
function PageMode.probe(doc)
    local empty = { comic = false, score = 0, reason = "未打开可重排 EPUB" }
    if not doc or type(doc.getDocumentFileContent) ~= "function" then
        return empty
    end

    local container = readInside(doc, "META-INF/container.xml")
    if not container then
        return { comic = false, score = 0, reason = "无 EPUB 容器（TXT/HTML/FB2 等按文字书处理）" }
    end

    local opf_path = container:match('full%-path%s*=%s*"([^"]+)"')
        or container:match("full%-path%s*=%s*'([^']+)'")
    if not opf_path then
        return { comic = false, score = 0, reason = "容器里找不到 OPF 路径" }
    end
    local opf = readInside(doc, opf_path)
    if not opf then
        return { comic = false, score = 0, reason = "OPF 读不到，按文字书处理" }
    end

    local score, reasons = 0, {}
    local function hit(n, why)
        score = score + n
        reasons[#reasons + 1] = why
    end

    local lopf = lower(opf)
    -- EPUB3 fixed-layout / pre-paginated: strongest signal for image books.
    if lopf:find("rendition:layout", 1, true)
        and lopf:find("pre-paginated", 1, true) then
        hit(4, "OPF 声明 pre-paginated（固定版式）")
    end
    if lopf:find("rendition:spread", 1, true) then
        hit(1, "OPF 有 rendition:spread")
    end
    if lopf:find('page%-progression%-direction%s*=%s*"rtl"')
        or lopf:find("page%-progression%-direction%s*=%s*'rtl'") then
        hit(1, "RTL 翻页方向（日漫常见）")
    end
    if lopf:find("manga", 1, true) or lopf:find("comic", 1, true)
        or lopf:find("bande dessin", 1, true) or opf:find("漫画", 1, true) then
        hit(3, "元数据含 manga/comic/漫画")
    end
    if lopf:find("page-spread", 1, true) then
        hit(1, "spine 含 page-spread")
    end

    -- First spine item: look at its XHTML. A comic page is basically one
    -- full-page image with (almost) no text.
    local base = opf_path:match("^(.*/)[^/]*$") or ""
    local first_idref = opf:match("<[iI][tT][eE][mM][rR][eE][fF][^>]-idref%s*=%s*\"([^\"]+)\"")
        or opf:match("<[iI][tT][eE][mM][rR][eE][fF][^>]-idref%s*=%s*'([^']+)'")
    local href = nil
    if first_idref then
        for tag in opf:gmatch("<[iI][tT][eE][mM][^>]*>") do
            local id = tag:match("id%s*=%s*\"([^\"]+)\"") or tag:match("id%s*=%s*'([^']+)'")
            if id == first_idref then
                href = tag:match("href%s*=%s*\"([^\"]+)\"") or tag:match("href%s*=%s*'([^']+)'")
                break
            end
        end
    end
    if href then
        -- href is relative to the OPF directory
        local page_path = href:match("^/") and href:sub(2) or (base .. href)
        local xhtml = readInside(doc, page_path)
        if xhtml then
            local images = countImages(xhtml)
            local text = textLength(xhtml)
            if images >= 1 and text < 120 then
                hit(4, string.format("首页几乎无文字（%d 字）且有 %d 张整页图", text, images))
            elseif images >= 1 then
                reasons[#reasons + 1] = string.format("首页有 %d 张图但也有 %d 字正文", images, text)
            else
                reasons[#reasons + 1] = "首页无图片"
            end
        else
            reasons[#reasons + 1] = "首页 XHTML 读不到"
        end
    end

    local comic = score >= 5
    local reason = #reasons > 0 and table.concat(reasons, "；") or "无漫画特征"
    return {
        comic = comic,
        score = score,
        reason = (comic and "疑似漫画：" or "按文字书：") .. reason,
    }
end

return PageMode
