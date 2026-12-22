local http = require("socket.http")
local socket = require("socket")
local ssl = require("ssl")
local Data = require("homehub_data")

local Network = {}
local MAX_BYTES = 512 * 1024
local TIMEOUT = 8

local function hasServerName(cert)
    local extensions = cert and cert:extensions()
    local san = extensions and extensions["2.5.29.17"]
    for _, name in ipairs(san and san.dNSName or {}) do
        if name:lower() == Data.host then
            return true
        end
    end
    return false
end

local function connect(ca_file)
    local stream = assert(socket.tcp())
    local connection = {}
    local deadline = socket.gettime() + TIMEOUT
    function connection:settimeout()
        return stream:settimeout(math.max(0, deadline - socket.gettime()), "t")
    end
    function connection:connect(host, port)
        if host ~= Data.host or tonumber(port) ~= 443 then
            stream:close()
            return nil, "unexpected host"
        end
        self:settimeout()
        local ok, err = stream:connect(host, port)
        if not ok then
            stream:close()
            return nil, err
        end
        local wrapped
        wrapped, err = ssl.wrap(stream, {
            mode = "client",
            protocol = "tlsv1_2",
            verify = "peer",
            cafile = ca_file,
        })
        if not wrapped then
            stream:close()
            return nil, err
        end
        stream = wrapped
        stream:sni(host)
        self:settimeout()
        ok, err = stream:dohandshake()
        if not ok or not hasServerName(stream:getpeercertificate()) then
            stream:close()
            return nil, err or "certificate name mismatch"
        end
        return 1
    end
    for _, method in ipairs({ "close", "send", "receive", "getfd", "dirty" }) do
        connection[method] = function(_, ...)
            if method == "send" or method == "receive" then
                connection:settimeout()
            end
            return stream[method](stream, ...)
        end
    end
    return connection
end

local function request(url, token, ca_file, limit, lists, body)
    local headers = {
        [lists and "X-Kindle-Token" or "X-Widget-Token"] = token,
        ["Accept"] = "application/json",
        ["Accept-Encoding"] = "identity",
    }
    if body then
        headers["Content-Type"] = "application/json"
        headers["Content-Length"] = tostring(#body)
    end
    local chunks, size = {}, 0
    local ok, code = http.request {
        url = url,
        method = body and "POST" or "GET",
        headers = headers,
        source = body and require("ltn12").source.string(body),
        redirect = false,
        create = function() return connect(ca_file) end,
        sink = function(chunk, err)
            if not chunk then
                if err then
                    return nil, err
                end
                return 1
            end
            size = size + #chunk
            if size > limit then
                return nil, "response too large"
            end
            chunks[#chunks + 1] = chunk
            return 1
        end,
    }
    if not ok then
        return nil, "Не удалось связаться с календарём."
    end
    if code == 401 or code == 403 then
        if lists then return nil, "Доступ к спискам отклонён. Подключите их заново.", code end
        return nil, "Сервер не принял код. Проверьте доступ виджетов и подключитесь заново."
    end
    if code ~= 200 then
        if not lists then return nil, "Сервер не смог отдать расписание." end
        if code == 404 then return nil, "Список или пункт не найден. Обновите списки.", code end
        if code == 422 then return nil, "Проверьте текст пункта.", code end
        return nil, "Сервер не смог обновить списки.", code
    end
    return table.concat(chunks)
end

function Network.fetch(token, ca_file, start_date, days)
    local month = days == 42
    local url = Data.origin .. ":443/api/widget?" .. (month and "days=42&week=true&kindle=true" or "days=7&week=true")
    if start_date then
        assert(Data.offset(start_date, 0) == start_date)
        url = url .. "&date_from=" .. start_date
    end
    return request(url, token, ca_file, month and 4 * MAX_BYTES or MAX_BYTES)
end

function Network.lists(token, ca_file, action)
    assert(#token == 36 and token:match("^kl1%.[%w_%-]+$"))
    local body = action and require("json").encode(action)
    return request(Data.origin .. ":443/api/kindle/lists", token, ca_file, 4 * MAX_BYTES, true, body)
end

return Network
