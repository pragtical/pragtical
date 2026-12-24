local test = require "core.test"
local core = require "core"
local common = require "core.common"
local config = require "core.config"
local Project = require "core.project"

test.describe("project", function()
  test.before_each(function(context)
    context.cache = config.project_files_cache
    context.limit = config.file_size_limit
    context.ignore_files = config.ignore_files
  end)

  test.after_each(function(context)
    config.project_files_cache = context.cache
    config.file_size_limit = context.limit
    config.ignore_files = context.ignore_files
    if context.projects then core.projects = context.projects end
    if context.root then common.rm(context.root, true) end
  end)

  test.test("file lookups distinguish open projects from external directories", function(context)
    context.root = core.temp_filename()
    test.ok(common.mkdirp(context.root))
    context.projects = core.projects
    local root = Project(context.root .. PATHSEP .. "one")
    local other = Project(context.root .. PATHSEP .. "two")
    core.projects = { root, other }
    local inside = other.path .. PATHSEP .. "file.txt"
    test.equal(core.find_project(inside), other)
    test.equal(core.current_project(inside), other)

    local outside = context.root .. PATHSEP .. "file.txt"
    test.equal(core.current_project_path(outside), root.path)
    assert(io.open(outside, "w")):close()
    test.is_nil(core.find_project(outside))
    test.equal(core.current_project_path(outside), context.root)
    local external, open, belongs = core.current_project(outside)
    test.equal(external.path, context.root)
    test.equal(open, false)
    test.equal(belongs, true)
  end)

  test.test("files includes the size limit and skips larger files", function(context)
    context.root = core.temp_filename()
    local dir = context.root .. PATHSEP .. "src"
    test.ok(common.mkdirp(dir))
    for name, text in pairs({ exact = "ab", larger = "abc", ignored = "a" }) do
      local file = assert(io.open(dir .. PATHSEP .. name, "wb"))
      file:write(text)
      file:close()
    end

    config.file_size_limit = 2 / 1e6
    config.ignore_files = { "^/src/ignored$" }
    local project = Project(context.root)
    local files = project:files()
    local owner, info, relative = files()
    test.equal(owner, project)
    test.equal(info.filename, dir .. PATHSEP .. "exact")
    test.equal(info.size, 2)
    test.equal(relative, "src" .. PATHSEP .. "exact")
    test.is_nil(files())
  end)

  test.test("fresh scans replace the cache only on completion", function(context)
    config.project_files_cache = true
    context.root = core.temp_filename()
    test.ok(common.mkdirp(context.root))
    local project = Project(context.root)
    local function write(name, contents)
      local file = assert(io.open(context.root .. PATHSEP .. name, "wb"))
      file:write(contents)
      file:close()
    end
    local function scan(options)
      local files = {}
      for _, info, path in project:files(options) do files[path] = info.size end
      return files
    end

    write("one", "a")
    scan { on_progress = function() return false end }
    test.is_nil(project.file_cache)
    test.same(scan(), { one = 1 })
    write("one", "ab")
    write("two", "abc")
    test.same(scan(), { one = 2 })
    scan { fresh = true, on_progress = function() return false end }
    test.same(scan(), { one = 2 })
    test.same(scan { fresh = true }, { one = 2, two = 3 })
    write("three", "a")
    test.same(scan(), { one = 2, two = 3 })

    project.file_cache.time = project.file_cache.time - config.project_files_cache_expiration * 60
    test.same(scan(), { one = 2, two = 3, three = 1 })
    config.ignore_files = { "^two$", "^three$" }
    test.same(scan { fresh = true }, { one = 2 })
    test.same(scan(), { one = 2 })
    config.project_files_cache = false
    write("four", "a")
    test.same(scan(), { one = 2, four = 1 })
    test.is_nil(project.file_cache)
  end)
end)
