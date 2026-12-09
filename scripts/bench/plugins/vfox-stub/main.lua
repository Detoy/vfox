-- Copyright 2026 Han Li and contributors
--
-- Licensed under the Apache License, Version 2.0 (the "License");
-- you may not use this file except in compliance with the License.
-- You may obtain a copy of the License at
--
--   http://www.apache.org/licenses/LICENSE-2.0
--
-- Unless required by applicable law or agreed to in writing, software
-- distributed under the License is distributed on an "AS IS" BASIS,
-- WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
-- See the License for the specific language governing permissions and
-- limitations under the License.

-- A vfox plugin for the benchmark stub. The stub is not installed through this
-- plugin: the benchmark registers each stub build as a version with
-- `vfox link stub@<version> <dir>`, so nothing is downloaded.
PLUGIN = {
    name = "stub",
    version = "0.1.0",
    description = "Benchmark stub runtime",
}

function PLUGIN:Available(ctx)
    return {
        { version = "1.0.0" },
        { version = "1.1.0" },
    }
end

function PLUGIN:PreInstall(ctx)
    return {
        version = ctx.version,
    }
end

function PLUGIN:EnvKeys(ctx)
    return {
        { key = "PATH", value = ctx.main.path .. "/bin" },
    }
end
