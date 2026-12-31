"""nvcat configuration: defaults, ~/.config/nvcat/config.toml, and NVCAT_* overrides.

Every key is optional. Defaults follow the XDG base directories and lazy.nvim's plugin layout, so a stock
Neovim with render-markdown.nvim installed through lazy.nvim works without a file. See config.example.toml.
"""

import glob
import os
from pathlib import Path
import re
import shutil

# key: (kind, description). Kinds: path, paths (list), string.
KEYS = {
  "nvim": ("string", "Neovim executable"),
  "plugin_dirs": ("paths", "Directories searched for plugin checkouts (globs allowed)"),
  "render_markdown": ("path", "render-markdown.nvim checkout (required)"),
  "icons": ("path", "mini.icons checkout (optional)"),
  "parser_dir": ("path", "Directory with parser/ and queries/, prepended to 'runtimepath' (optional)"),
  "lua_path": ("path", "Directory added to Lua's package.path, for themes that require() modules (optional)"),
  "theme": ("path", "Lua file returning a table with apply() (optional; takes precedence over colorscheme)"),
  "colorscheme": ("string", "Colorscheme name on the runtimepath (optional; Neovim's default otherwise)"),
  "markdown_options": ("path", "Lua file that calls require('render-markdown').setup(opts) or returns opts "
                               "(optional; render-markdown defaults otherwise)"),
  "pager": ("string", "Pager for complete output: nvim (built in), less (less -R), or a command line"),
  "pager_init": ("path", "Lua file returning a table with apply(), run in the nvim pager after it sets its keys "
                         "(optional; for smooth scrolling and your own keys)"),
  "hyperlinks": ("string", "OSC 8 hyperlinks for Markdown links: auto, always or never"),
  "link_schemes": ("words", "URL schemes that become hyperlinks, a list or separated by spaces or commas, or all"),
  "background": ("string", "The background the default colors and a colorscheme are for: auto, dark or light"),
  "color_depth": ("string", "Colors in the output: 24bit, 256 or 16, for terminals without 24-bit color"),
  "sandbox": ("string", "Where the kernel has no Landlock: required (refuse to render) or optional (warn and go on)"),
  "color": ("string", "Color in the output: auto, always or never (unset: NO_COLOR, then always)"),
  "pace": ("string", "Print to a terminal at a readable pace: on, off, or visible characters per second"),
  "statusline": ("string", "Status line in the nvim pager: default, full, powerline, none, or a format of {tokens}"),
  "scrollbar": ("bool", "Scrollbar in the nvim pager"),
  "wrap": ("bool", "Wrap long lines in the nvim pager (Alt-w turns it off and on)"),
  "nerd_font": ("bool", "Nerd Font icons in the nvim pager's status line; off: plain characters"),
  "editor": ("string", "Editor that Ctrl-e in the nvim pager opens, a command line given +LINE and the file "
                       "(default: the nvim setting)"),
}
OPTIONAL = {"icons", "parser_dir", "lua_path", "theme", "colorscheme", "markdown_options", "pager_init"}


class ConfigError(Exception):
  pass


def xdg(name, fallback):
  return Path(os.environ.get(name) or Path.home() / fallback)


def config_file():
  return Path(os.environ.get("NVCAT_CONFIG") or xdg("XDG_CONFIG_HOME", ".config") / "nvcat/config.toml")


def expand(value):
  return Path(os.path.expandvars(os.path.expanduser(str(value))))


def expand_command(value):
  """An executable's name or path with ~ and variables expanded. Not as a Path, which would make ./nvim a name to look up."""
  return os.path.expandvars(os.path.expanduser(value))


def find_plugin(dirs, name):
  for directory in dirs:
    candidate = directory / name
    if candidate.is_dir():
      return candidate
  return None


def defaults():
  data = xdg("XDG_DATA_HOME", ".local/share")
  # The Neovim setup that NVIM_APPNAME names comes first, then the usual one, which has what the other lacks.
  homes = [data / name for name in dict.fromkeys([os.environ.get("NVIM_APPNAME") or "nvim", "nvim"])]
  return {
    "nvim": shutil.which("nvim"),
    "plugin_dirs": [home / place for home in homes for place in ("lazy", "site/pack/*/start", "site/pack/*/opt")],
    "parser_dir": next((home / "site" for home in homes if (home / "site/parser").is_dir()), data / "nvim/site"),
    "background": "auto",
    "color_depth": "24bit",
    "sandbox": "required",
    "pager": "nvim",
    "hyperlinks": "auto",
    "statusline": "default",
    "scrollbar": True,
    "wrap": True,
    "nerd_font": True,
    "link_schemes": DEFAULT_LINK_SCHEMES,
  }


# The values of the keys that take one of a few words.
CHOICES = {"hyperlinks": ["auto", "always", "never"], "color": ["auto", "always", "never"], "background": ["auto", "dark", "light"],
           "color_depth": ["24bit", "256", "16"], "sandbox": ["required", "optional"]}
DEFAULT_LINK_SCHEMES = ["http", "https", "mailto"]
# The nvim pager's status line: its styles, and the tokens of a format of one's own (as pager_ui.lua fills them).
STATUSLINE_STYLES = ["default", "full", "powerline", "none"]
STATUSLINE_TOKENS = ["icon", "file", "files", "filetype", "size", "line", "lines", "column", "percent", "search", "tail", "wrap",
                     "="]
BOOLEANS = {"true": True, "on": True, "yes": True, "1": True, "false": False, "off": False, "no": False, "0": False}


def statusline_problem(value):
  """Why value is not a status line style or format, or None."""
  if value in STATUSLINE_STYLES:
    return None
  unknown = [token for token in re.findall(r"\{([^{}]*)\}", value) if token not in STATUSLINE_TOKENS]
  if unknown:
    return (f"statusline: {{{unknown[0]}}} is not a token; use "
            + " ".join(f"{{{token}}}" for token in STATUSLINE_TOKENS) + f", or one of {', '.join(STATUSLINE_STYLES)}")
  if "{" not in value:
    return f"statusline: {value!r} is not {', '.join(STATUSLINE_STYLES)} or a format with {{tokens}}"
  return None
DEFAULT_PACE = 800.0  # Visible characters per second: about ten full lines of 80 columns.


def pace_rate(value):
  """The characters per second a pace setting means, or None for no pacing. Raises ValueError for a bad one."""
  if value in (None, "", "off"):
    return None
  if value == "on":
    return DEFAULT_PACE
  try:
    rate = float(value)
  except ValueError:
    rate = 0
  if not 0 < rate < float("inf"):
    raise ValueError(f"pace: {value!r} is not on, off or a positive number of characters per second")
  return rate


def environment_overrides():
  values = {}
  for key, (kind, _) in KEYS.items():
    raw = os.environ.get("NVCAT_" + key.upper())
    if raw is not None:
      values[key] = raw.split(os.pathsep) if kind == "paths" else raw
  return values


def load(path=None):
  """Return (settings, sources): settings maps every key to a resolved value or None."""
  path = Path(path) if path else config_file()
  values, sources = defaults(), {key: "default" for key in KEYS}
  if path.is_file():
    import tomllib  # Only with a config file: about 4 ms of every start otherwise.
    try:
      parsed = tomllib.loads(path.read_text(encoding="utf-8"))
    except (tomllib.TOMLDecodeError, UnicodeDecodeError, OSError) as error:
      raise ConfigError(f"{path}: {error}") from error
    unknown = sorted(set(parsed) - set(KEYS))
    if unknown:
      raise ConfigError(f"{path}: unknown keys: {', '.join(unknown)}")
    values.update(parsed)
    sources.update({key: str(path) for key in parsed})
  overrides = environment_overrides()
  values.update(overrides)
  sources.update({key: "NVCAT_" + key.upper() for key in overrides})

  settings = {}
  for key, (kind, _) in KEYS.items():
    value = values.get(key)
    if value in (None, ""):
      settings[key] = None
    elif kind in ("path", "paths") and not all(
        isinstance(item, (str, Path)) for item in (value if kind == "paths" and isinstance(value, list) else [value])):
      raise ConfigError(f"{sources[key]}: {key} must be a path" + (" or a list of them" if kind == "paths" else ""))
    elif kind == "paths":
      if isinstance(value, (str, Path)):
        value = [value]
      settings[key] = [Path(match) for item in value for match in sorted(glob.glob(str(expand(item))))]
    elif kind == "path":
      settings[key] = expand(value)
    elif kind == "bool":
      setting = value if isinstance(value, bool) else BOOLEANS.get(str(value).strip().lower())
      if setting is None:
        raise ConfigError(f"{sources[key]}: {key} must be true or false (or on, off, yes, no, 1, 0), not {value!r}")
      settings[key] = setting
    elif kind == "words":
      words = value if isinstance(value, list) else str(value).replace(",", " ").split()
      settings[key] = [str(word).lower() for word in words]
    else:
      settings[key] = expand_command(str(value)) if key == "nvim" else str(value)
  if settings["render_markdown"] is None:
    settings["render_markdown"] = find_plugin(settings["plugin_dirs"], "render-markdown.nvim")
    sources["render_markdown"] = "plugin_dirs"
  if settings["icons"] is None and "icons" not in values:
    settings["icons"] = find_plugin(settings["plugin_dirs"], "mini.icons")
    sources["icons"] = "plugin_dirs"
  return settings, sources


def problems(settings):
  """Return (errors, warnings) for missing required and optional pieces."""
  errors, warnings = [], []
  if not settings["nvim"]:
    errors.append("Neovim not found (set nvim, or put nvim on PATH)")
  elif not shutil.which(settings["nvim"]):
    errors.append(f"Neovim executable not found or not executable: {settings['nvim']} (nvim setting or --nvim)")
  render_markdown = settings["render_markdown"]
  if not render_markdown or not (render_markdown / "lua/render-markdown").is_dir():
    errors.append("render-markdown.nvim not found (set render_markdown, or install it under plugin_dirs)")
  for key, words in CHOICES.items():
    if settings[key] is not None and settings[key] not in words:
      errors.append(f"{key}: {settings[key]!r} is not {', '.join(words[:-1])} or {words[-1]}")
  for scheme in settings["link_schemes"] or []:
    if not re.fullmatch(r"[a-z][a-z0-9+.-]*", scheme):
      errors.append(f"link_schemes: {scheme!r} is not a URL scheme")
  if settings["statusline"] and (problem := statusline_problem(settings["statusline"])):
    errors.append(problem)
  try:
    pace_rate(settings["pace"])
  except ValueError as error:
    errors.append(str(error))
  for key in sorted(OPTIONAL):
    value = settings[key]
    if isinstance(value, Path) and not value.exists():
      warnings.append(f"{key}: {value} does not exist; skipped")
  if settings["icons"] is None:
    warnings.append("icons: mini.icons not found; rendering without an icon provider")
  return errors, warnings


def runtime_paths(settings):
  """Settings for profile.lua, with missing optional paths dropped."""
  def existing(key):
    value = settings[key]
    return str(value) if isinstance(value, Path) and value.exists() else None
  paths = {
    "render_markdown": str(settings["render_markdown"]),
    "icons": existing("icons"),
    "parser_dir": existing("parser_dir"),
    "lua_path": existing("lua_path"),
    "theme": existing("theme"),
    "pager_init": existing("pager_init"),
    "link_schemes": settings["link_schemes"] or DEFAULT_LINK_SCHEMES,
    "colorscheme": settings["colorscheme"],
    "background": settings["background"] if settings["background"] != "auto" else None,
    "color_depth": settings["color_depth"],
    "markdown_options": existing("markdown_options"),
  }
  # Unset keys are dropped: msgpack nil arrives in Lua as vim.NIL, which is truthy.
  return {key: value for key, value in paths.items() if value is not None}
