// Loaded by Node before the HTML server. vscode-langservers-extracted looks for TypeScript's declarations one
// node_modules too deep, so without this `document.` completes nothing inside <script>.
const fs = require("fs")
const path = require("path")
const { createRequire } = require("module")

const read = fs.readFileSync
fs.readFileSync = function (file, ...rest) {
  const lib = typeof file === "string" && /[\\/]typescript[\\/]lib[\\/](lib\.[^\\/]*ts)$/.exec(file)
  if (lib && !fs.existsSync(file)) {
    try {
      const typescript = createRequire(fs.realpathSync(process.argv[1])).resolve("typescript")
      file = path.join(path.dirname(typescript), lib[1])
    } catch {}
  }
  return read.call(this, file, ...rest)
}
