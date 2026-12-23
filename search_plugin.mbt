// Runtime extension point for search plugins: a plugin manifest can declare
// declarative HTTP search backends (`search_providers`). The plugin discovery
// package parses the manifest and registers active providers here; the core
// `web_search` tool appends them to the `auto` fallback chain and can execute
// them by name without depending on the plugin package (no cycle).

///|
/// Reserved names cannot be used by plugin search providers: they are either
/// built-in providers or control tokens for the `provider` parameter.
pub fn is_valid_plugin_search_provider_name(name : String) -> Bool {
  if name == "" {
    return false
  }
  match name {
    "auto" | "off" | "none" | "disabled" | "bing" | "bing_rss" | "bing-rss" |
    "firecrawl" | "exa" => false
    _ => {
      for ch in name {
        let c = ch.to_int()
        let ok = (c >= 97 && c <= 122) || (c >= 48 && c <= 57) || c == 95 ||
          c == 45
        if !ok {
          return false
        }
      }
      true
    }
  }
}

///|
/// Normalize a manifest `response_format` value. Returns "invalid" when the
/// value is not supported (the manifest parser skips such providers).
pub fn normalize_search_format(raw : String) -> String {
  match lower_ascii_string(raw.trim().to_owned()) {
    "" | "json" => "json"
    "rss" | "xml" | "bing_rss" | "bing-rss" => "rss"
    "firecrawl" => "firecrawl"
    "exa" | "exa_sse" | "exa-sse" => "exa"
    _ => "invalid"
  }
}

///|
/// A declarative HTTP search backend contributed by a plugin manifest.
pub struct SearchProviderDef {
  name : String
  label : String
  description : String
  plugin_name : String
  url : String
  http_method : String
  headers : Array[(String, String)]
  body : String
  api_key_env : String
  response_format : String
  items_path : String
  title_field : String
  url_field : String
  snippet_field : String
  timeout_ms : Int
}

///|
pub fn SearchProviderDef::make(
  name : String,
  plugin_name : String,
  url : String,
  label~ : String = "",
  description~ : String = "",
  http_method~ : String = "GET",
  headers~ : Array[(String, String)] = [],
  body~ : String = "",
  api_key_env~ : String = "",
  response_format~ : String = "json",
  items_path~ : String = "results",
  title_field~ : String = "title",
  url_field~ : String = "url",
  snippet_field~ : String = "snippet",
  timeout_ms~ : Int = 15000,
) -> SearchProviderDef {
  let n = lower_ascii_string(name.trim().to_owned())
  let lbl = if label.trim() == "" { n } else { label.trim().to_owned() }
  let m = if lower_ascii_string(http_method.trim().to_owned()) == "post" {
    "POST"
  } else {
    "GET"
  }
  let fmt0 = normalize_search_format(response_format)
  let fmt = if fmt0 == "invalid" { "json" } else { fmt0 }
  let ip = items_path.trim().to_owned()
  let tf = title_field.trim().to_owned()
  let uf = url_field.trim().to_owned()
  let sf = snippet_field.trim().to_owned()
  {
    name: n,
    label: lbl,
    description: description.trim().to_owned(),
    plugin_name,
    url: url.trim().to_owned(),
    http_method: m,
    headers,
    body,
    api_key_env: api_key_env.trim().to_owned(),
    response_format: fmt,
    items_path: if ip == "" { "results" } else { ip },
    title_field: if tf == "" { "title" } else { tf },
    url_field: if uf == "" { "url" } else { uf },
    snippet_field: if sf == "" { "snippet" } else { sf },
    timeout_ms: timeout_ms.clamp(min=1000, max=60000),
  }
}

///|
pub fn SearchProviderDef::name(self : SearchProviderDef) -> String {
  self.name
}

///|
pub fn SearchProviderDef::label(self : SearchProviderDef) -> String {
  self.label
}

///|
pub fn SearchProviderDef::description(self : SearchProviderDef) -> String {
  self.description
}

///|
pub fn SearchProviderDef::plugin_name(self : SearchProviderDef) -> String {
  self.plugin_name
}

///|
pub fn SearchProviderDef::url(self : SearchProviderDef) -> String {
  self.url
}

///|
pub fn SearchProviderDef::http_method(self : SearchProviderDef) -> String {
  self.http_method
}

///|
pub fn SearchProviderDef::headers(self : SearchProviderDef) -> Array[(String, String)] {
  self.headers
}

///|
pub fn SearchProviderDef::body(self : SearchProviderDef) -> String {
  self.body
}

///|
pub fn SearchProviderDef::api_key_env(self : SearchProviderDef) -> String {
  self.api_key_env
}

///|
pub fn SearchProviderDef::response_format(self : SearchProviderDef) -> String {
  self.response_format
}

///|
pub fn SearchProviderDef::items_path(self : SearchProviderDef) -> String {
  self.items_path
}

///|
pub fn SearchProviderDef::title_field(self : SearchProviderDef) -> String {
  self.title_field
}

///|
pub fn SearchProviderDef::url_field(self : SearchProviderDef) -> String {
  self.url_field
}

///|
pub fn SearchProviderDef::snippet_field(self : SearchProviderDef) -> String {
  self.snippet_field
}

///|
pub fn SearchProviderDef::timeout_ms(self : SearchProviderDef) -> Int {
  self.timeout_ms
}

///|
let g_plugin_search_providers : Ref[Array[SearchProviderDef]] = Ref([])

///|
/// Replace the active plugin search provider list (called after plugin
/// discovery / when plugins are enabled or disabled).
pub fn set_plugin_search_providers(defs : Array[SearchProviderDef]) -> Unit {
  g_plugin_search_providers.val = defs
  log_debug("plugin search providers 注入: \{defs.length()} 个")
}

///|
pub fn plugin_search_provider_defs() -> Array[SearchProviderDef] {
  g_plugin_search_providers.val
}

///|
pub fn plugin_search_provider_names() -> Array[String] {
  let out : Array[String] = []
  for d in g_plugin_search_providers.val {
    out.push(d.name)
  }
  out
}

///|
pub fn find_plugin_search_provider(name : String) -> SearchProviderDef? {
  let n = lower_ascii_string(name.trim().to_owned())
  for d in g_plugin_search_providers.val {
    if d.name == n {
      return Some(d)
    }
  }
  None
}
