-- LuaTools Manifest Backup
-- This plugin never downloads content or changes Steam files automatically.

local fs = require("fs")
local logger = require("logger")
local millennium = require("millennium")
local http = require("http")
local json = require("json")
local utils = require("utils")
local last_bridge_launch = 0
local last_bridge_launch_error = nil

local function default_backup_root()
    local profile = os.getenv("USERPROFILE") or os.getenv("HOME") or "."
    return fs.join(profile, "Documents", "LuaToolsManifestBackup")
end

local function steam_paths()
    local steam = millennium.steam_path()
    return {
        lua = fs.join(steam, "config", "stplug-in"),
        manifests = fs.join(steam, "depotcache"),
    }
end

local function is_safe_root(path)
    return type(path) == "string" and #path > 3 and not path:find("%.%.[\\/]")
end

local function ensure_directory(path)
    if fs.exists(path) then return true end
    local ok, err = fs.create_directories(path)
    if not ok then return nil, err end
    return true
end

local function copy_extension(source, destination, extension, skip_existing)
    local copied, skipped, errors = 0, 0, {}
    if not fs.is_directory(source) then return copied, skipped, errors end

    local entries, err = fs.list(source)
    if not entries then return copied, skipped, { err } end

    for _, entry in ipairs(entries) do
        if entry.is_file and fs.extension(entry.name):lower() == extension then
            local target = fs.join(destination, entry.name)
            if skip_existing and fs.exists(target) then
                skipped = skipped + 1
            else
                local ok, copy_err = fs.copy(entry.path, target, false)
                if ok then copied = copied + 1 else table.insert(errors, copy_err or entry.name) end
            end
        end
    end
    return copied, skipped, errors
end

local function latest_revision(root)
    local revisions = fs.join(root, "revisions")
    if not fs.is_directory(revisions) then return nil end
    local entries = fs.list(revisions)
    if not entries then return nil end
    local latest = nil
    for _, entry in ipairs(entries) do
        if entry.is_directory and (not latest or entry.name > latest.name) then latest = entry end
    end
    return latest and latest.path or nil
end

local function result(ok, message, details)
    return { ok = ok, message = message, details = details or {} }
end

local function parameter(value, name)
    if type(value) == "table" then return value[name] end
    return value
end

local function current_plugin_directory()
    if not debug or not debug.getinfo then return nil end
    local ok, info = pcall(debug.getinfo, 1, "S")
    local source = ok and info and tostring(info.source or "") or ""
    source = source:gsub("^@", ""):gsub("/", "\\")
    return source:match("^(.*)\\backend\\[^\\]+$")
end

local function read_text(path)
    local file = io.open(path, "rb")
    if not file then return nil end
    local content = file:read("*a")
    file:close()
    return content
end

local function referenced_manifest_names(lua_directory)
    local selected = {}
    for _, entry in ipairs(fs.list(lua_directory) or {}) do
        if entry.is_file and fs.extension(entry.name):lower() == ".lua" then
            local content = (read_text(entry.path) or ""):lower()
            for depot, manifest in content:gmatch("setmanifestid%s*%(%s*(%d+)%s*,%s*['\"](%d+)['\"]") do
                selected[depot .. "_" .. manifest .. ".manifest"] = true
            end
        end
    end
    return selected
end

local function copy_named_files(source, destination, names, skip_existing)
    local copied, skipped, errors = 0, 0, {}
    for name in pairs(names) do
        local source_file, target = fs.join(source, name), fs.join(destination, name)
        if not fs.exists(source_file) then
            table.insert(errors, "Manifesto necessário não encontrado: " .. name)
        elseif skip_existing and fs.exists(target) then
            skipped = skipped + 1
        else
            local ok, copy_err = fs.copy(source_file, target, false)
            if ok then copied = copied + 1 else table.insert(errors, copy_err or name) end
        end
    end
    return copied, skipped, errors
end

local function bridge_files()
    local plugin = current_plugin_directory()
    if plugin then
        local directory = fs.join(plugin, "google-drive-bridge")
        local executable = fs.join(directory, "LuaGamesBackup.GoogleDrive.exe")
        if fs.exists(executable) then
            return executable, fs.join(directory, "data", "bridge-session.json"), fs.join(directory, "oauth-client.json")
        end
    end

    -- Alguns runtimes do Millennium ocultam o caminho do arquivo Lua em debug.
    -- Localizamos o diretório pelo manifesto, sem depender do nome da pasta.
    local plugins = fs.join(millennium.steam_path(), "millennium", "plugins")
    -- O pacote oficial usa este nome de pasta; a busca pelo manifesto abaixo
    -- continua cobrindo instalações que tenham sido renomeadas.
    local default_bridge = fs.join(plugins, "lua-games-backup", "google-drive-bridge")
    local default_executable = fs.join(default_bridge, "LuaGamesBackup.GoogleDrive.exe")
    if fs.exists(default_executable) then
        return default_executable, fs.join(default_bridge, "data", "bridge-session.json"), fs.join(default_bridge, "oauth-client.json")
    end
    for _, entry in ipairs(fs.list(plugins) or {}) do
        if not entry.is_file then
            local directory = entry.path or fs.join(plugins, tostring(entry.name or ""))
            local manifest = read_text(fs.join(directory, "plugin.json")) or ""
            if manifest:match('"name"%s*:%s*"lua_games_backup"') then
                local bridge = fs.join(directory, "google-drive-bridge")
                local executable = fs.join(bridge, "LuaGamesBackup.GoogleDrive.exe")
                if fs.exists(executable) then
                    return executable, fs.join(bridge, "data", "bridge-session.json"), fs.join(bridge, "oauth-client.json")
                end
            end
        end
    end
    return nil, nil
end

local function oauth_client_is_configured()
    local _, _, config_path = bridge_files()
    if not config_path then return false end
    local content = read_text(config_path)
    if not content then return false end
    local ok, config = pcall(json.decode, content)
    if not ok or type(config) ~= "table" then return false end
    return type(config.clientId) == "string"
        and config.clientId:lower():match("%.apps%.googleusercontent%.com$") ~= nil
        and not config.clientId:upper():match("^COLE_")
        and type(config.brokerUrl) == "string"
        and config.brokerUrl:lower():match("^https://") ~= nil
end

local function start_bridge()
    local executable = bridge_files()
    if not executable or not fs.exists(executable) then return false, "O executável da ponte não foi encontrado." end
    local now = os.time()
    -- Startup sync and cloud-status RPCs can overlap while Windows is still
    -- displaying its security prompt. Do not ask Windows to launch a second
    -- copy while the first launch attempt is settling.
    if last_bridge_launch > 0 and now - last_bridge_launch < 45 then return true end
    local call_ok, output, exit_code = pcall(function()
        -- Use Millennium's process helper instead of calling Win32 through LuaJIT FFI.
        -- The native call can crash the Lua VM on current Millennium builds.
        -- `start` detaches the long-running bridge so this request can return.
        return utils.exec('start "" "' .. executable .. '"')
    end)
    if not call_ok then
        last_bridge_launch = 0
        last_bridge_launch_error = tostring(output)
        return false, last_bridge_launch_error
    end
    if exit_code ~= 0 then
        last_bridge_launch = 0
        last_bridge_launch_error = tostring(output or "") .. " (código " .. tostring(exit_code) .. ")"
        return false, last_bridge_launch_error
    end
    last_bridge_launch = now
    last_bridge_launch_error = nil
    return true
end


local function read_bridge_connection()
    local _, session_path = bridge_files()
    if not session_path then return nil, "O serviço seguro do Google Drive não foi encontrado." end
    local file = io.open(session_path, "rb")
    if not file then return nil, "A ponte local ainda não está em execução." end
    local content = file:read("*a")
    file:close()
    local ok, value = pcall(json.decode, content)
    if not ok or type(value) ~= "table" or type(value.token) ~= "string" or not value.port then
        return nil, "O arquivo de sessão da ponte local está inválido."
    end
    return { url = "http://127.0.0.1:" .. tostring(value.port), token = value.token }
end

local function bridge_connection()
    local connection = read_bridge_connection()
    if connection then return connection end
    local started, start_error = start_bridge()
    if not started then return nil, "Não foi possível iniciar a ponte local: " .. tostring(start_error or last_bridge_launch_error or "erro desconhecido") end
    local deadline = os.clock() + 1.0
    repeat connection = read_bridge_connection() until connection or os.clock() >= deadline
    if not connection then return nil, "A ponte foi iniciada, mas ainda não abriu a conexão local. Tente novamente em alguns segundos." end
    return connection
end

-- A status probe must never start/restart the bridge or retry a dead session.
-- It is called repeatedly by the settings panel and must stay within the RPC budget.
local function bridge_status_probe()
    local configured = oauth_client_is_configured()
    if not configured then return { ok = true, configured = false, connected = false } end

    local connection = read_bridge_connection()
    if not connection then
        return { ok = true, configured = true, connected = nil, message = "A ponte ainda não respondeu; o login continua disponível." }
    end

    local call_ok, response = pcall(http.request, connection.url .. "/status", {
        method = "POST",
        data = "{}",
        headers = { ["Content-Type"] = "application/json", ["X-LuaTools-Bridge-Token"] = connection.token },
        timeout = 1,
    })
    if not call_ok or not response then
        return { ok = true, configured = true, connected = nil, message = "Não foi possível verificar a conexão agora; o login continua disponível." }
    end
    local decode_ok, decoded = pcall(json.decode, response.body or "")
    if not decode_ok or type(decoded) ~= "table" or type(response.status) ~= "number" or response.status < 200 or response.status >= 300 then
        return { ok = true, configured = true, connected = nil, message = "Não foi possível verificar a conexão agora; o login continua disponível." }
    end
    return {
        ok = true,
        configured = decoded.configured == true or configured,
        connected = decoded.connected == true,
        sync_message = decoded.sync_message,
    }
end

local function bridge_request_existing(path, payload, timeout_seconds)
    local connection, connection_error = read_bridge_connection()
    if not connection then return nil, connection_error end
    local call_ok, response, err = pcall(http.request, connection.url .. path, {
        method = "POST",
        data = json.encode(payload or {}),
        headers = { ["Content-Type"] = "application/json", ["X-LuaTools-Bridge-Token"] = connection.token },
        timeout = timeout_seconds or 1,
    })
    if not call_ok then return nil, tostring(response) end
    if not response then return nil, err end
    local decode_ok, decoded = pcall(json.decode, response.body or "")
    if not decode_ok or type(decoded) ~= "table" then return nil, "A ponte respondeu em um formato inválido." end
    if type(response.status) ~= "number" or response.status < 200 or response.status >= 300 then
        return nil, decoded.error or ("A ponte respondeu com HTTP " .. tostring(response.status))
    end
    return decoded
end

---@ffi
function backup_get_default_backup_root()
    return default_backup_root()
end

---@ffi
function backup_get_status(root)
    root = parameter(root, "root")
    root = (type(root) == "string" and #root > 0) and root or default_backup_root()
    local paths = steam_paths()
    local latest = latest_revision(root)
    return {
        steam_path = millennium.steam_path(),
        lua_folder = paths.lua,
        manifest_folder = paths.manifests,
        backup_root = root,
        latest_backup = latest or "",
        has_lua_folder = fs.is_directory(paths.lua),
        has_manifest_folder = fs.is_directory(paths.manifests),
        has_backup = latest ~= nil,
    }
end

---@ffi
function backup_create_backup(root)
    root = parameter(root, "root")
    root = (type(root) == "string" and #root > 0) and root or default_backup_root()
    if not is_safe_root(root) then return result(false, "Escolha uma pasta de backup válida.") end

    local paths = steam_paths()
    local stamp = os.date("!%Y-%m-%dT%H-%M-%SZ")
    local revision = fs.join(root, "revisions", stamp)
    local lua_destination = fs.join(revision, "stplug-in")
    local manifest_destination = fs.join(revision, "depotcache")

    local ok, err = ensure_directory(lua_destination)
    if not ok then return result(false, "Não foi possível criar a pasta de backup: " .. tostring(err)) end
    ok, err = ensure_directory(manifest_destination)
    if not ok then return result(false, "Não foi possível criar a pasta de backup: " .. tostring(err)) end

    local lua_count, _, lua_errors = copy_extension(paths.lua, lua_destination, ".lua", false)
    local manifest_count, _, manifest_errors = copy_named_files(paths.manifests, manifest_destination, referenced_manifest_names(paths.lua), false)
    local errors = #lua_errors + #manifest_errors
    local metadata = io.open(fs.join(revision, "README.txt"), "w")
    if metadata then
        metadata:write("LuaTools Manifest Backup\nCreated: " .. stamp .. "\nLua files: " .. lua_count .. "\nManifest files: " .. manifest_count .. "\n")
        metadata:close()
    end
    if errors > 0 then
        return result(false, "Backup concluído parcialmente; alguns arquivos não puderam ser copiados.", { revision = revision, lua = lua_count, manifests = manifest_count, errors = errors })
    end
    return result(true, "Backup criado. Guarde esta pasta em outra unidade ou nuvem antes de formatar.", { revision = revision, lua = lua_count, manifests = manifest_count })
end

---@ffi
function backup_restore_latest(root)
    root = parameter(root, "root")
    root = (type(root) == "string" and #root > 0) and root or default_backup_root()
    local revision = latest_revision(root)
    if not revision then return result(false, "Nenhum backup encontrado nesta pasta.") end

    local paths = steam_paths()
    local ok, err = ensure_directory(paths.lua)
    if not ok then return result(false, "Não foi possível preparar a pasta Lua: " .. tostring(err)) end
    ok, err = ensure_directory(paths.manifests)
    if not ok then return result(false, "Não foi possível preparar a pasta de manifestos: " .. tostring(err)) end

    local lua_count, lua_skipped, lua_errors = copy_extension(fs.join(revision, "stplug-in"), paths.lua, ".lua", true)
    local manifest_count, manifest_skipped, manifest_errors = copy_extension(fs.join(revision, "depotcache"), paths.manifests, ".manifest", true)
    local errors = #lua_errors + #manifest_errors
    if errors > 0 then
        return result(false, "Restauração concluída parcialmente. Nenhum arquivo existente foi sobrescrito.", { lua = lua_count, manifests = manifest_count, skipped = lua_skipped + manifest_skipped, errors = errors })
    end
    return result(true, "Restauração concluída. Reinicie o Steam para ele recarregar os arquivos.", { lua = lua_count, manifests = manifest_count, skipped = lua_skipped + manifest_skipped })
end

local function bridge_request(path, payload, timeout_seconds)
    local connection, connection_error = bridge_connection()
    if not connection then return nil, connection_error end
    local function send(current)
        -- Use the generic entry point: the native post wrapper in Millennium
        -- 3.4 reads the wrong Lua stack argument and drops method/body/headers.
        local call_ok, response, err = pcall(http.request, current.url .. path, {
            method = "POST",
            data = json.encode(payload or {}),
            headers = { ["Content-Type"] = "application/json", ["X-LuaTools-Bridge-Token"] = current.token },
            timeout = timeout_seconds or 60,
        })
        if not call_ok then return nil, tostring(response) end
        return response, err
    end
    local response, err = send(connection)
    if not response then
        -- A closed bridge leaves its last session file behind. Invalidate only
        -- the session we just tried, then relaunch and wait for a fresh token.
        local _, session_path = bridge_files()
        local content = session_path and read_text(session_path) or nil
        local current = nil
        if content then
            local decoded_ok, value = pcall(json.decode, content)
            current = decoded_ok and value or nil
        end
        if type(current) == "table" and current.token == connection.token and os and os.remove then
            local remove_ok, removed = pcall(os.remove, session_path)
            if remove_ok and removed then last_bridge_launch = 0 end
        end
        connection = bridge_connection()
        if connection then response, err = send(connection) end
    end
    if not response then return nil, err end
    local decode_ok, decoded = pcall(json.decode, response.body or "")
    if not decode_ok or type(decoded) ~= "table" then return nil, "A ponte respondeu em um formato inválido." end
    if type(response.status) ~= "number" or response.status < 200 or response.status >= 300 then
        return nil, (decoded and decoded.error) or ("A ponte respondeu com HTTP " .. tostring(response.status))
    end
    return decoded
end

---@ffi
function backup_connect_google_drive(params)
    local response, err = bridge_request("/connect", {}, 1)
    if not response then return result(false, err) end
    return result(true, response.message or "O navegador padrão foi aberto para você autorizar o Google Drive.")
end

---@ffi
function backup_get_cloud_status()
    return bridge_status_probe()
end

---@ffi
function backup_startup_sync()
    -- Never launch a process or wait for a dead bridge from Steam's startup path.
    -- If the bridge is already active, its own worker performs the sync in background.
    local response, err = bridge_request_existing("/startup", {}, 1)
    if not response then return result(true, "Sincronização automática aguardando a ponte do Google Drive.", { deferred = true }) end
    return result(true, response.message or "Verificação automática concluída.")
end

---@ffi
function backup_cloud_backup(params)
    local response, err = bridge_request("/v1/backup", { steam_path = millennium.steam_path() })
    if not response then return result(false, err) end
    return result(true, response.message or "Backup enviado ao Google Drive.", response.details)
end

---@ffi
function backup_cloud_restore(params)
    local response, err = bridge_request("/v1/restore", { steam_path = millennium.steam_path() })
    if not response then return result(false, err) end
    return result(true, response.message or "Backup restaurado do Google Drive.", response.details)
end

-- Millennium 2.x discovers frontend-callable methods from this module.
require("rpc_functions")

local function on_load()
    logger:info("LuaTools Manifest Backup carregado")
    millennium.ready()
end

return { on_load = on_load }
