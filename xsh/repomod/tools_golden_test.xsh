##! Replay recorded Python CLI scenarios against isolated native worlds.
##! Fixture recipes were captured from the retired scenario setup, separately from
##! tools-golden.json. Text deltas reduce repeated policy and catalog inputs.
use fleet.intent

type Object = intent.Object
const recipes = r"""{
"pool":[
{"text":"[user]\n\tname = T\n\temail = t@example.invalid\n"},
{"text":"version = 4\n\n[workspace]\nroot = \"<ROOT>/work\"\npersonal_owner = \"acme\"\n\n[repos.acme]\ntool = [\"tool\", \"rust\"]\ndual-a = [\"tool\"]\nnocheckout = [\"tool\"]\nsrc = [\"library\", \"rust\"]\nsite = [\"app\"]\nshell = [\"config\"]\nold = [\"IGNORE\", \"tool\"]\npending = []\nretired = [\"tool\"]\n\n[repos.other]\ndual-b = [\"tool\"]\nhelper = [\"tool\"]\nmarketing = [\"app\"]\nunlisted = [\"system\"]\n\n[archived]\n\"acme/retired\" = true\n"},
{"text":"version = 1\nmaintainer = \"Acme Maintainer\"\nprocedure = \"https://example.test/procedure\"\nowners = [\"acme\", \"other\"]\ninstall_manifest = \".local/state/sync/dl-owned.verified.json\"\n\n[producers.\"acme/tool\"]\nupstream = \"up/tool\"\nsources = [\"acme/tool-fork\", \"other/tool-fork\"]\n\n[producers.\"acme/tool\".commands]\ntool = { help = { source = \"src/help.rs\", test = \"tests/help.rs\" } }\ntool-gap = { gap = \"help is generated upstream\" }\ntool-record = { help = { source = \"src/help.rs\", test = \"tests/help.rs\" }, record = \".local/state/dl/tool-record\" }\ntool-up = { help = { source = \"src/help.rs\", test = \"tests/help.rs\" }, installed_from = \"up/tool\" }\ntool-alt = { exempt = \"companion\", launcher_dir = \".alt/bin\" }\n\n[producers.\"acme/dual-a\".commands]\ndup = { exempt = \"first\" }\n\n[producers.\"other/dual-b\".commands]\ndup = { exempt = \"second\" }\n\n[producers.\"acme/nocatalog\".commands]\noutside-tool = { exempt = \"not catalogued\" }\n\n[producers.\"acme/nocheckout\".commands]\nnochk = { exempt = \"never cloned\" }\n\n[producers.\"other/helper\".commands]\nhelper = { help = { source = \"a.rs\", test = \"b.rs\" } }\nhelper-exempt = { exempt = \"companion\" }\n\n[not_applicable]\n\"acme/site\" = \"web application\"\n\"other/marketing\" = \"static site\"\n"},
{"text":"#!/bin/sh\n"},
{"text":"x\n"},
{"text":"#!/bin/sh\necho one\n"},
{"text":"{\"schema\": 1, \"entries\": {\"<ROOT>/home/.local/bin/helper\": {\"kind\": \"F\", \"fingerprint\": \"de299ab1d2252fd1e83a2308aafd3bc3d59ad83e1df1430b9ac9427c388d2016\"}}}"},
{"text":"#!/bin/sh\necho two\n"},
{"base":6,"prefix":50,"suffix":4,"middle":"tool\": {\"kind\": \"F\", \"fingerprint\": \"e6dc0170e42ad42cd6d8e33f9b5507088db0fec2bf20a6917ace34d53932d32d"},
{"text":"release-aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\n"},
{"text":"#!/bin/sh\necho installed\n"},
{"text":"x:release-bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb:y\n"},
{"text":"release-short\n"},
{"text":"#!/bin/sh\necho changed\n"},
{"base":6,"prefix":39,"suffix":101,"middle":"other/else"},
{"base":6,"prefix":11,"suffix":101,"middle":"2, \"entries\": {\"<ROOT>/home/.local/bin/tool"},
{"base":8,"prefix":69,"suffix":3,"middle":""},
{"text":"[1]"},
{"text":"{not json"},
{"base":8,"prefix":87,"suffix":4,"middle":"a0e270a3e050d56fb72c7086a003c251772fc4663631a1b48249b1ebf43f8cbf\"}, \"<ROOT>/home/.local/share/tool-bundle\": {\"kind\": \"D\", \"fingerprint\": \"2a1f8498077b6db7d1e6336790f1ce862c94955e123306d93977ec68736fa90b"},
{"text":"release-cccccccccccccccccccccccccccccccccccccccc\n"},
{"text":"data\n"},
{"text":"#!/bin/sh\necho bundled\n"},
{"base":19,"prefix":87,"suffix":142,"middle":"257e6120e6b148efcb379b78384c2d8d40d22e23c9a9eccc8562f4d46d7847fa"},
{"text":"changed\n"},
{"base":19,"prefix":87,"suffix":5,"middle":"79ee31b8d2e81c5edd08bc13d7074be4761777acda5984e65a1b669d0fb4843"},
{"text":"release-dddddddddddddddddddddddddddddddddddddddd\nd749d73a6de24dfe718b3d7e31ebd7d35837e7b1c1158d6f54933de6296afc74  tool-record\n"},
{"text":"#!/bin/sh\nrecord\n"},
{"base":26,"prefix":0,"suffix":79,"middle":"not a tag"},
{"base":26,"prefix":48,"suffix":79,"middle":"\r"},
{"base":26,"prefix":49,"suffix":14,"middle":"0000000000000000000000000000000000000000000000000000000000000000"},
{"base":26,"prefix":115,"suffix":1,"middle":"other"},
{"text":""},
{"base":6,"prefix":50,"suffix":101,"middle":"tool-up"},
{"base":6,"prefix":40,"suffix":101,"middle":"alt/bin/tool-alt"},
{"text":"not executable\n"},
{"text":"release-eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee\n"},
{"base":33,"prefix":54,"suffix":101,"middle":""},
{"base":1,"prefix":392,"suffix":0,"middle":"\"acme/nocheckout\" = true\n"},
{"base":1,"prefix":141,"suffix":251,"middle":"IGNORE\", \""},
{"base":1,"prefix":140,"suffix":246,"middle":""},
{"base":2,"prefix":379,"suffix":779,"middle":""},
{"base":2,"prefix":200,"suffix":2,"middle":".commands]\ntool = { exempt = \"x\" }\n\n[producers.\"acme/dual-a\".commands]\ndual = { exempt = \"x\" }\n\n[producers.\"acme/nocheckout\".commands]\nn = { exempt = \"x\" }\n\n[producers.\"other/dual-b\".commands]\ndualb = { exempt = \"x\" }\n\n[producers.\"other/helper\".commands]\nh = { exempt = \"x\" }\n\n[not_applicable]\n\"acme/site\" = \"web\"\n\"acme/shell\" = \"config\"\n\"other/marketing\" = \"web\"\n\"other/unlisted\" = \"system"},
{"base":2,"prefix":190,"suffix":2,"middle":"Acme/Tool\".commands]\nthing = { exempt = \"x\" }\n\n[not_applicable]\n\"ACME/site\" = \"web\"\n\"acme/Shell\" = \"z"},
{"base":42,"prefix":211,"suffix":2,"middle":"\"b.x\" = { gap = \"g1\" }\n\"b-y\" = { exempt = \"e\" }\na = { help = { source = \"s\", test = \"t\" } }\nz = { gap = \"g2\" }\n\n[not_applicable]\n\"other/marketing\" = \"m\"\n\"acme/site\" = \"s"},
{"base":38,"prefix":392,"suffix":1,"middle":"\n[overrides.\"acme/tool\"]\nignore = [\"owned-tool-support\"]\nignore_reason = \"skip\""},
{"base":45,"prefix":410,"suffix":58,"middle":"old"},
{"base":2,"prefix":1208,"suffix":0,"middle":"\n[producers.\"acme/old\".commands]\nolder = { exempt = \"x\" }\n"},
{"base":2,"prefix":1148,"suffix":60,"middle":"tool-x\" = \"x\"\n\"acme/tool\" = \"x\"\n\"acme/"},
{"text":"\nREPO = \"acme/media-build\"\nOTHER = \"someone/else\"\n\ndef install_release(prog):\n    owners = {\n        **{name: \"acme\" for name in (\"tool\", \"short\")},\n        \"renamed\": \"acme\",\n    }\n    repo = {\"short\": \"short-rs\"}.get(prog, prog)\n    url = f\"https://github.com/{owners[prog]}/{repo}/releases\"\n\ndef install_lz():\n    fetch(\"https://github.com/acme/lz/releases.atom\")\n    fetch(\"https://github.com/upstream/fd/releases/latest\")\n"},
{"base":1,"prefix":174,"suffix":218,"middle":"usr = [\"config\"]\nmedia-build = [\"tool\"]\nlz = [\"IGNORE\", \"tool\"]\nrenamed = [\"tool\"]\ninstalled = [\"tool\"]\nshort-rs = [\"library\"]\n"},
{"base":2,"prefix":1126,"suffix":82,"middle":"producers.\"acme/usr\"]\ninstaller = \"tools/installer.py\"\nbin = [\"bin\"]\n\n[producers.\"acme/usr\".commands]\nusr-cmd = { exempt = \"runner\" }\n\n["},
{"text":"\n\"\"\"Docstring naming acme/doc-only and https://github.com/acme/in-doc/blob.\"\"\"\n# comment mentioning acme/comment-only\nNAMES = (\"acme/site\", \"acme/installed\", 'other/helper', b\"acme/bytes-only\")\nURL = (\"https://github.com/acme/\"\n       \"joined/releases\")\nRAW = r\"acme/raw\\n\"\nESC = \"acme/\\x65scaped\"\nCONT = \"acme/line\\\ncont\"\nFORMAT = f\"acme/{NAMES[0]}\" f\"acme/glued\"\nNESTED = f\"{'acme/in-expr'}\"\n\n@decorate({\"deco\": \"acme\"})\ndef decorated(name=\"x\", extra={\"dflt\": \"other\"}):\n    mapping = {\"deco\": \"x\", \"dflt\": \"y\"}\n    return {k: \"acme\" for k in (\"comp-a\", \"comp-b\")}\n\nasync def not_tracked():\n    return {\"later\": \"acme\"}\n\nclass Holder:\n    def method(self):\n        return {\"meth\": \"other\"}, {\"meth2\": \"acme\"}\n"},
{"text":"version = = 1\n"},
{"text":"version = 1\nprocedure = \"https://example.test/procedure\"\nowners = [\"acme\", \"other\"]\ninstall_manifest = \".local/state/sync/dl-owned.verified.json\"\n[producers]\n[not_applicable]\n"},
{"base":47,"prefix":1209,"suffix":1,"middle":"extra = 1"},
{"base":2,"prefix":10,"suffix":1197,"middle":"2"},
{"base":2,"prefix":98,"suffix":1095,"middle":""},
{"base":2,"prefix":98,"suffix":1095,"middle":"1"},
{"base":2,"prefix":97,"suffix":1094,"middle":"\"acme\""},
{"base":2,"prefix":177,"suffix":1,"middle":"producers = 1\n[not_applicable]"},
{"base":2,"prefix":739,"suffix":469,"middle":"[producers.\"acme\".commands]\nx = { exempt = \"x\" }\n[producers.\"acme/dual-a\".commands.dummy]\n"},
{"base":2,"prefix":1004,"suffix":201,"middle":"strang"},
{"base":2,"prefix":223,"suffix":985,"middle":"bogus = 1\n"},
{"base":2,"prefix":944,"suffix":218,"middle":"]\nupstream = \"a/b\""},
{"base":2,"prefix":955,"suffix":217,"middle":""},
{"base":2,"prefix":233,"suffix":938,"middle":"\"x\""},
{"base":2,"prefix":235,"suffix":944,"middle":"no"},
{"base":63,"prefix":224,"suffix":986,"middle":"in = \"x\""},
{"base":68,"prefix":229,"suffix":986,"middle":"[\"../x\"]"},
{"base":68,"prefix":223,"suffix":987,"middle":"installer = \"/etc/passwd"},
{"base":2,"prefix":216,"suffix":991,"middle":""},
{"base":2,"prefix":214,"suffix":987,"middle":"\"\"up\n/tool\"\""},
{"base":2,"prefix":640,"suffix":560,"middle":"\"bad name\""},
{"base":2,"prefix":675,"suffix":508,"middle":"bogus = 1"},
{"base":2,"prefix":653,"suffix":533,"middle":""},
{"base":2,"prefix":675,"suffix":509,"middle":"gap = \"x"},
{"base":2,"prefix":651,"suffix":506,"middle":"\"x\""},
{"base":2,"prefix":345,"suffix":839,"middle":""},
{"base":2,"prefix":321,"suffix":837,"middle":"\"x\""},
{"base":2,"prefix":333,"suffix":875,"middle":"./"},
{"base":2,"prefix":509,"suffix":672,"middle":"/abs"},
{"base":2,"prefix":691,"suffix":509,"middle":"a/../b"},
{"base":2,"prefix":699,"suffix":509,"middle":"/"},
{"base":2,"prefix":394,"suffix":788,"middle":" "},
{"base":2,"prefix":631,"suffix":572,"middle":""},
{"base":2,"prefix":1156,"suffix":1,"middle":"3"},
{"base":2,"prefix":1147,"suffix":60,"middle":""},
{"base":48,"prefix":1152,"suffix":68,"middle":"\" = \"overlap"},
{"base":2,"prefix":26,"suffix":1167,"middle":""},
{"base":2,"prefix":55,"suffix":1121,"middle":"1"},
{"base":2,"prefix":136,"suffix":1033,"middle":"./x"},
{"text":"version = = 4"},
{"text":"version = 9\n"},
{"text":"version = 4\n[repos.acme]\ntool = [\"tool\"]\n"},
{"text":"version = 4\n[workspace]\nroot = \"<ROOT>/work\"\npersonal_owner = \"acme\"\n[repos.acme]\ntool = [\"tool\", \"bogus\"]\n"},
{"base":95,"prefix":91,"suffix":3,"middle":"rust"},
{"base":95,"prefix":99,"suffix":3,"middle":"tool"},
{"base":95,"prefix":69,"suffix":0,"middle":""},
{"base":94,"prefix":13,"suffix":28,"middle":"workspace]\nroot = \"relative\"\npersonal_owner = \"acme\"\n["}
],
"cases":[
{"name":"which-unknown","args":["tools","which","nosuch"],"extra_path":["{bin}"],"env":{},"dirs":0,"files":0,"links":0,"repos":0},
{"name":"which-ambiguous","args":["tools","which","dup"],"extra_path":["{bin}"],"env":{},"dirs":0,"files":0,"links":0,"repos":0},
{"name":"which-uncatalogued","args":["tools","which","outside-tool"],"extra_path":["{bin}","{root}/elsewhere"],"env":{},"dirs":1,"files":1,"links":0,"repos":0},
{"name":"which-missing-checkout","args":["tools","which","nochk"],"extra_path":["{bin}"],"env":{},"dirs":0,"files":0,"links":0,"repos":0},
{"name":"which-not-installed","args":["tools","which","tool"],"extra_path":["{bin}"],"env":{},"dirs":2,"files":2,"links":0,"repos":1},
{"name":"which-origin-mismatch","args":["tools","which","tool"],"extra_path":["{bin}"],"env":{},"dirs":2,"files":3,"links":0,"repos":2},
{"name":"which-origin-ssh","args":["tools","which","tool"],"extra_path":["{bin}"],"env":{},"dirs":2,"files":3,"links":0,"repos":3},
{"name":"which-origin-ssh-url","args":["tools","which","tool"],"extra_path":["{bin}"],"env":{},"dirs":2,"files":3,"links":0,"repos":4},
{"name":"which-origin-userinfo","args":["tools","which","tool"],"extra_path":["{bin}"],"env":{},"dirs":2,"files":3,"links":0,"repos":5},
{"name":"which-origin-port","args":["tools","which","tool"],"extra_path":["{bin}"],"env":{},"dirs":2,"files":3,"links":0,"repos":6},
{"name":"which-origin-query","args":["tools","which","tool"],"extra_path":["{bin}"],"env":{},"dirs":2,"files":3,"links":0,"repos":7},
{"name":"which-origin-http","args":["tools","which","tool"],"extra_path":["{bin}"],"env":{},"dirs":2,"files":3,"links":0,"repos":8},
{"name":"which-origin-other-host","args":["tools","which","tool"],"extra_path":["{bin}"],"env":{},"dirs":2,"files":3,"links":0,"repos":9},
{"name":"which-origin-none","args":["tools","which","tool"],"extra_path":["{bin}"],"env":{},"dirs":2,"files":3,"links":0,"repos":10},
{"name":"which-origin-two-urls","args":["tools","which","tool"],"extra_path":["{bin}"],"env":{},"dirs":2,"files":2,"links":0,"repos":11},
{"name":"which-not-a-checkout","args":["tools","which","tool"],"extra_path":["{bin}"],"env":{},"dirs":3,"files":0,"links":0,"repos":0},
{"name":"which-git-symlink","args":["tools","which","tool"],"extra_path":["{bin}"],"env":{},"dirs":4,"files":0,"links":1,"repos":0},
{"name":"which-checkout-symlink","args":["tools","which","tool"],"extra_path":["{bin}"],"env":{},"dirs":5,"files":4,"links":2,"repos":12},
{"name":"which-other-owner-checkout","args":["tools","which","helper"],"extra_path":["{bin}"],"env":{},"dirs":6,"files":5,"links":0,"repos":13},
{"name":"which-source-link-clean","args":["tools","which","tool"],"extra_path":["{bin}"],"env":{},"dirs":2,"files":2,"links":3,"repos":1},
{"name":"which-source-link-modified","args":["tools","which","tool"],"extra_path":["{bin}"],"env":{},"dirs":2,"files":6,"links":3,"repos":1},
{"name":"which-source-link-untracked","args":["tools","which","tool"],"extra_path":["{bin}"],"env":{},"dirs":2,"files":7,"links":4,"repos":1},
{"name":"which-source-link-foreign-origin","args":["tools","which","tool"],"extra_path":["{bin}"],"env":{},"dirs":7,"files":8,"links":5,"repos":14},
{"name":"which-source-link-no-origin","args":["tools","which","tool"],"extra_path":["{bin}"],"env":{},"dirs":8,"files":9,"links":6,"repos":15},
{"name":"which-manifest-valid","args":["tools","which","tool"],"extra_path":["{bin}"],"env":{},"dirs":9,"files":10,"links":0,"repos":1},
{"name":"which-manifest-inline-record","args":["tools","which","tool"],"extra_path":["{bin}"],"env":{},"dirs":9,"files":11,"links":0,"repos":1},
{"name":"which-manifest-no-revision","args":["tools","which","tool"],"extra_path":["{bin}"],"env":{},"dirs":10,"files":12,"links":0,"repos":1},
{"name":"which-manifest-bad-revision","args":["tools","which","tool"],"extra_path":["{bin}"],"env":{},"dirs":9,"files":13,"links":0,"repos":1},
{"name":"which-manifest-stale","args":["tools","which","tool"],"extra_path":["{bin}"],"env":{},"dirs":10,"files":14,"links":0,"repos":1},
{"name":"which-manifest-absent","args":["tools","which","tool"],"extra_path":["{bin}"],"env":{},"dirs":2,"files":15,"links":0,"repos":1},
{"name":"which-manifest-other-entry","args":["tools","which","tool"],"extra_path":["{bin}"],"env":{},"dirs":11,"files":16,"links":0,"repos":1},
{"name":"which-manifest-symlink","args":["tools","which","tool"],"extra_path":["{bin}"],"env":{},"dirs":10,"files":17,"links":7,"repos":1},
{"name":"which-manifest-schema","args":["tools","which","tool"],"extra_path":["{bin}"],"env":{},"dirs":10,"files":18,"links":0,"repos":1},
{"name":"which-manifest-invalid-entry","args":["tools","which","tool"],"extra_path":["{bin}"],"env":{},"dirs":10,"files":19,"links":0,"repos":1},
{"name":"which-manifest-not-object","args":["tools","which","tool"],"extra_path":["{bin}"],"env":{},"dirs":10,"files":20,"links":0,"repos":1},
{"name":"which-manifest-broken-json","args":["tools","which","tool"],"extra_path":["{bin}"],"env":{},"dirs":10,"files":21,"links":0,"repos":1},
{"name":"which-manifest-covered-directory","args":["tools","which","tool"],"extra_path":["{bin}"],"env":{},"dirs":12,"files":22,"links":8,"repos":1},
{"name":"which-manifest-covered-changed","args":["tools","which","tool"],"extra_path":["{bin}"],"env":{},"dirs":12,"files":23,"links":8,"repos":1},
{"name":"which-manifest-covered-missing","args":["tools","which","tool"],"extra_path":["{bin}"],"env":{},"dirs":12,"files":24,"links":8,"repos":1},
{"name":"which-record-valid","args":["tools","which","tool-record"],"extra_path":["{bin}"],"env":{},"dirs":13,"files":25,"links":0,"repos":1},
{"name":"which-record-no-tag","args":["tools","which","tool-record"],"extra_path":["{bin}"],"env":{},"dirs":13,"files":26,"links":0,"repos":1},
{"name":"which-record-crlf","args":["tools","which","tool-record"],"extra_path":["{bin}"],"env":{},"dirs":13,"files":27,"links":0,"repos":1},
{"name":"which-record-mismatch","args":["tools","which","tool-record"],"extra_path":["{bin}"],"env":{},"dirs":13,"files":28,"links":0,"repos":1},
{"name":"which-record-other-command","args":["tools","which","tool-record"],"extra_path":["{bin}"],"env":{},"dirs":13,"files":29,"links":0,"repos":1},
{"name":"which-record-absent","args":["tools","which","tool-record"],"extra_path":["{bin}"],"env":{},"dirs":2,"files":30,"links":0,"repos":1},
{"name":"which-record-empty","args":["tools","which","tool-record"],"extra_path":["{bin}"],"env":{},"dirs":13,"files":31,"links":0,"repos":1},
{"name":"which-upstream-install","args":["tools","which","tool-up"],"extra_path":["{bin}"],"env":{},"dirs":10,"files":32,"links":0,"repos":1},
{"name":"which-shadowed","args":["tools","which","tool"],"extra_path":["{root}/shadow","{bin}"],"env":{},"dirs":14,"files":33,"links":3,"repos":1},
{"name":"which-unmanaged-only","args":["tools","which","tool"],"extra_path":["{root}/elsewhere-bin"],"env":{},"dirs":15,"files":34,"links":0,"repos":1},
{"name":"which-alt-launcher-dir","args":["tools","which","tool-alt"],"extra_path":["{home}/.alt/bin"],"env":{},"dirs":16,"files":35,"links":0,"repos":1},
{"name":"which-noise-candidates","args":["tools","which","tool"],"extra_path":["{root}/noise","{root}/dirs","{root}/dangling","{bin}","{bin}/","","{home}/./.local/bin"],"env":{},"dirs":17,"files":36,"links":9,"repos":1},
{"name":"which-xdg-state","args":["tools","which","tool"],"extra_path":["{bin}"],"env":{"XDG_STATE_HOME":"<ROOT>/state"},"dirs":18,"files":37,"links":0,"repos":1},
{"name":"which-archived-producer","args":["tools","which","nochk"],"extra_path":["{bin}"],"env":{},"dirs":0,"files":38,"links":0,"repos":0},
{"name":"which-ignored-producer","args":["tools","which","nochk"],"extra_path":["{bin}"],"env":{},"dirs":0,"files":39,"links":0,"repos":0},
{"name":"which-pending-producer","args":["tools","which","nochk"],"extra_path":["{bin}"],"env":{},"dirs":0,"files":40,"links":0,"repos":0},
{"name":"coverage-base","args":["tools","coverage"],"extra_path":[],"env":{},"dirs":0,"files":0,"links":0,"repos":0},
{"name":"coverage-no-gaps","args":["tools","coverage"],"extra_path":[],"env":{},"dirs":0,"files":41,"links":0,"repos":0},
{"name":"coverage-all-covered","args":["tools","coverage"],"extra_path":[],"env":{},"dirs":0,"files":42,"links":0,"repos":0},
{"name":"coverage-mixed-case","args":["tools","coverage"],"extra_path":[],"env":{},"dirs":0,"files":43,"links":0,"repos":0},
{"name":"coverage-ordering","args":["tools","coverage"],"extra_path":[],"env":{},"dirs":0,"files":44,"links":0,"repos":0},
{"name":"coverage-blanket-override","args":["tools","coverage"],"extra_path":[],"env":{},"dirs":0,"files":45,"links":0,"repos":0},
{"name":"coverage-blanket-ignored-producer","args":["tools","coverage"],"extra_path":[],"env":{},"dirs":0,"files":46,"links":0,"repos":0},
{"name":"coverage-archived-producer","args":["tools","coverage"],"extra_path":[],"env":{},"dirs":0,"files":38,"links":0,"repos":0},
{"name":"coverage-ignored-producer","args":["tools","coverage"],"extra_path":[],"env":{},"dirs":0,"files":39,"links":0,"repos":0},
{"name":"coverage-pending-producer","args":["tools","coverage"],"extra_path":[],"env":{},"dirs":0,"files":40,"links":0,"repos":0},
{"name":"coverage-producer-also-exempt","args":["tools","coverage"],"extra_path":[],"env":{},"dirs":0,"files":47,"links":0,"repos":0},
{"name":"coverage-installer","args":["tools","coverage"],"extra_path":[],"env":{},"dirs":19,"files":48,"links":0,"repos":0},
{"name":"coverage-installer-mixed","args":["tools","coverage"],"extra_path":[],"env":{},"dirs":19,"files":49,"links":0,"repos":0},
{"name":"coverage-installer-empty","args":["tools","coverage"],"extra_path":[],"env":{},"dirs":19,"files":50,"links":0,"repos":0},
{"name":"coverage-installer-absent","args":["tools","coverage"],"extra_path":[],"env":{},"dirs":19,"files":51,"links":0,"repos":0},
{"name":"coverage-installer-directory","args":["tools","coverage"],"extra_path":[],"env":{},"dirs":20,"files":51,"links":0,"repos":0},
{"name":"coverage-installer-uncatalogued","args":["tools","coverage"],"extra_path":[],"env":{},"dirs":19,"files":52,"links":0,"repos":0},
{"name":"coverage-installer-symlinked-checkout","args":["tools","coverage"],"extra_path":[],"env":{},"dirs":21,"files":53,"links":10,"repos":0},
{"name":"coverage-installer-not-utf8","args":["tools","coverage"],"extra_path":[],"env":{},"dirs":19,"files":54,"links":0,"repos":0},
{"name":"policy-error-symlink-coverage","args":["tools","coverage"],"extra_path":[],"env":{},"dirs":0,"files":55,"links":11,"repos":0},
{"name":"policy-error-symlink-which","args":["tools","which","tool","--json"],"extra_path":[],"env":{},"dirs":0,"files":55,"links":11,"repos":0},
{"name":"policy-error-absent-coverage","args":["tools","coverage"],"extra_path":[],"env":{},"dirs":0,"files":56,"links":0,"repos":0},
{"name":"policy-error-absent-which","args":["tools","which","tool","--json"],"extra_path":[],"env":{},"dirs":0,"files":56,"links":0,"repos":0},
{"name":"policy-error-syntax-coverage","args":["tools","coverage"],"extra_path":[],"env":{},"dirs":0,"files":57,"links":0,"repos":0},
{"name":"policy-error-syntax-which","args":["tools","which","tool","--json"],"extra_path":[],"env":{},"dirs":0,"files":57,"links":0,"repos":0},
{"name":"policy-error-missing-key-coverage","args":["tools","coverage"],"extra_path":[],"env":{},"dirs":0,"files":58,"links":0,"repos":0},
{"name":"policy-error-missing-key-which","args":["tools","which","tool","--json"],"extra_path":[],"env":{},"dirs":0,"files":58,"links":0,"repos":0},
{"name":"policy-error-extra-key-coverage","args":["tools","coverage"],"extra_path":[],"env":{},"dirs":0,"files":59,"links":0,"repos":0},
{"name":"policy-error-extra-key-which","args":["tools","which","tool","--json"],"extra_path":[],"env":{},"dirs":0,"files":59,"links":0,"repos":0},
{"name":"policy-error-version-coverage","args":["tools","coverage"],"extra_path":[],"env":{},"dirs":0,"files":60,"links":0,"repos":0},
{"name":"policy-error-version-which","args":["tools","which","tool","--json"],"extra_path":[],"env":{},"dirs":0,"files":60,"links":0,"repos":0},
{"name":"policy-error-owners-empty-coverage","args":["tools","coverage"],"extra_path":[],"env":{},"dirs":0,"files":61,"links":0,"repos":0},
{"name":"policy-error-owners-empty-which","args":["tools","which","tool","--json"],"extra_path":[],"env":{},"dirs":0,"files":61,"links":0,"repos":0},
{"name":"policy-error-owners-types-coverage","args":["tools","coverage"],"extra_path":[],"env":{},"dirs":0,"files":62,"links":0,"repos":0},
{"name":"policy-error-owners-types-which","args":["tools","which","tool","--json"],"extra_path":[],"env":{},"dirs":0,"files":62,"links":0,"repos":0},
{"name":"policy-error-owners-scalar-coverage","args":["tools","coverage"],"extra_path":[],"env":{},"dirs":0,"files":63,"links":0,"repos":0},
{"name":"policy-error-owners-scalar-which","args":["tools","which","tool","--json"],"extra_path":[],"env":{},"dirs":0,"files":63,"links":0,"repos":0},
{"name":"policy-error-producers-table-coverage","args":["tools","coverage"],"extra_path":[],"env":{},"dirs":0,"files":64,"links":0,"repos":0},
{"name":"policy-error-producers-table-which","args":["tools","which","tool","--json"],"extra_path":[],"env":{},"dirs":0,"files":64,"links":0,"repos":0},
{"name":"policy-error-producer-key-coverage","args":["tools","coverage"],"extra_path":[],"env":{},"dirs":0,"files":65,"links":0,"repos":0},
{"name":"policy-error-producer-key-which","args":["tools","which","tool","--json"],"extra_path":[],"env":{},"dirs":0,"files":65,"links":0,"repos":0},
{"name":"policy-error-producer-outside-coverage","args":["tools","coverage"],"extra_path":[],"env":{},"dirs":0,"files":66,"links":0,"repos":0},
{"name":"policy-error-producer-outside-which","args":["tools","which","tool","--json"],"extra_path":[],"env":{},"dirs":0,"files":66,"links":0,"repos":0},
{"name":"policy-error-producer-keys-coverage","args":["tools","coverage"],"extra_path":[],"env":{},"dirs":0,"files":67,"links":0,"repos":0},
{"name":"policy-error-producer-keys-which","args":["tools","which","tool","--json"],"extra_path":[],"env":{},"dirs":0,"files":67,"links":0,"repos":0},
{"name":"policy-error-producer-no-commands-coverage","args":["tools","coverage"],"extra_path":[],"env":{},"dirs":0,"files":68,"links":0,"repos":0},
{"name":"policy-error-producer-no-commands-which","args":["tools","which","tool","--json"],"extra_path":[],"env":{},"dirs":0,"files":68,"links":0,"repos":0},
{"name":"policy-error-commands-empty-coverage","args":["tools","coverage"],"extra_path":[],"env":{},"dirs":0,"files":69,"links":0,"repos":0},
{"name":"policy-error-commands-empty-which","args":["tools","which","tool","--json"],"extra_path":[],"env":{},"dirs":0,"files":69,"links":0,"repos":0},
{"name":"policy-error-sources-scalar-coverage","args":["tools","coverage"],"extra_path":[],"env":{},"dirs":0,"files":70,"links":0,"repos":0},
{"name":"policy-error-sources-scalar-which","args":["tools","which","tool","--json"],"extra_path":[],"env":{},"dirs":0,"files":70,"links":0,"repos":0},
{"name":"policy-error-sources-entry-coverage","args":["tools","coverage"],"extra_path":[],"env":{},"dirs":0,"files":71,"links":0,"repos":0},
{"name":"policy-error-sources-entry-which","args":["tools","which","tool","--json"],"extra_path":[],"env":{},"dirs":0,"files":71,"links":0,"repos":0},
{"name":"policy-error-bin-scalar-coverage","args":["tools","coverage"],"extra_path":[],"env":{},"dirs":0,"files":72,"links":0,"repos":0},
{"name":"policy-error-bin-scalar-which","args":["tools","which","tool","--json"],"extra_path":[],"env":{},"dirs":0,"files":72,"links":0,"repos":0},
{"name":"policy-error-bin-entry-coverage","args":["tools","coverage"],"extra_path":[],"env":{},"dirs":0,"files":73,"links":0,"repos":0},
{"name":"policy-error-bin-entry-which","args":["tools","which","tool","--json"],"extra_path":[],"env":{},"dirs":0,"files":73,"links":0,"repos":0},
{"name":"policy-error-installer-absolute-coverage","args":["tools","coverage"],"extra_path":[],"env":{},"dirs":0,"files":74,"links":0,"repos":0},
{"name":"policy-error-installer-absolute-which","args":["tools","which","tool","--json"],"extra_path":[],"env":{},"dirs":0,"files":74,"links":0,"repos":0},
{"name":"policy-error-upstream-bad-coverage","args":["tools","coverage"],"extra_path":[],"env":{},"dirs":0,"files":75,"links":0,"repos":0},
{"name":"policy-error-upstream-bad-which","args":["tools","which","tool","--json"],"extra_path":[],"env":{},"dirs":0,"files":75,"links":0,"repos":0},
{"name":"policy-error-upstream-multiline-coverage","args":["tools","coverage"],"extra_path":[],"env":{},"dirs":0,"files":76,"links":0,"repos":0},
{"name":"policy-error-upstream-multiline-which","args":["tools","which","tool","--json"],"extra_path":[],"env":{},"dirs":0,"files":76,"links":0,"repos":0},
{"name":"policy-error-command-name-coverage","args":["tools","coverage"],"extra_path":[],"env":{},"dirs":0,"files":77,"links":0,"repos":0},
{"name":"policy-error-command-name-which","args":["tools","which","tool","--json"],"extra_path":[],"env":{},"dirs":0,"files":77,"links":0,"repos":0},
{"name":"policy-error-command-keys-coverage","args":["tools","coverage"],"extra_path":[],"env":{},"dirs":0,"files":78,"links":0,"repos":0},
{"name":"policy-error-command-keys-which","args":["tools","which","tool","--json"],"extra_path":[],"env":{},"dirs":0,"files":78,"links":0,"repos":0},
{"name":"policy-error-command-none-coverage","args":["tools","coverage"],"extra_path":[],"env":{},"dirs":0,"files":79,"links":0,"repos":0},
{"name":"policy-error-command-none-which","args":["tools","which","tool","--json"],"extra_path":[],"env":{},"dirs":0,"files":79,"links":0,"repos":0},
{"name":"policy-error-command-two-coverage","args":["tools","coverage"],"extra_path":[],"env":{},"dirs":0,"files":80,"links":0,"repos":0},
{"name":"policy-error-command-two-which","args":["tools","which","tool","--json"],"extra_path":[],"env":{},"dirs":0,"files":80,"links":0,"repos":0},
{"name":"policy-error-command-not-table-coverage","args":["tools","coverage"],"extra_path":[],"env":{},"dirs":0,"files":81,"links":0,"repos":0},
{"name":"policy-error-command-not-table-which","args":["tools","which","tool","--json"],"extra_path":[],"env":{},"dirs":0,"files":81,"links":0,"repos":0},
{"name":"policy-error-help-keys-coverage","args":["tools","coverage"],"extra_path":[],"env":{},"dirs":0,"files":82,"links":0,"repos":0},
{"name":"policy-error-help-keys-which","args":["tools","which","tool","--json"],"extra_path":[],"env":{},"dirs":0,"files":82,"links":0,"repos":0},
{"name":"policy-error-help-not-table-coverage","args":["tools","coverage"],"extra_path":[],"env":{},"dirs":0,"files":83,"links":0,"repos":0},
{"name":"policy-error-help-not-table-which","args":["tools","which","tool","--json"],"extra_path":[],"env":{},"dirs":0,"files":83,"links":0,"repos":0},
{"name":"policy-error-help-path-coverage","args":["tools","coverage"],"extra_path":[],"env":{},"dirs":0,"files":84,"links":0,"repos":0},
{"name":"policy-error-help-path-which","args":["tools","which","tool","--json"],"extra_path":[],"env":{},"dirs":0,"files":84,"links":0,"repos":0},
{"name":"policy-error-record-absolute-coverage","args":["tools","coverage"],"extra_path":[],"env":{},"dirs":0,"files":85,"links":0,"repos":0},
{"name":"policy-error-record-absolute-which","args":["tools","which","tool","--json"],"extra_path":[],"env":{},"dirs":0,"files":85,"links":0,"repos":0},
{"name":"policy-error-launcher-dotdot-coverage","args":["tools","coverage"],"extra_path":[],"env":{},"dirs":0,"files":86,"links":0,"repos":0},
{"name":"policy-error-launcher-dotdot-which","args":["tools","which","tool","--json"],"extra_path":[],"env":{},"dirs":0,"files":86,"links":0,"repos":0},
{"name":"policy-error-launcher-trailing-coverage","args":["tools","coverage"],"extra_path":[],"env":{},"dirs":0,"files":87,"links":0,"repos":0},
{"name":"policy-error-launcher-trailing-which","args":["tools","which","tool","--json"],"extra_path":[],"env":{},"dirs":0,"files":87,"links":0,"repos":0},
{"name":"policy-error-gap-empty-coverage","args":["tools","coverage"],"extra_path":[],"env":{},"dirs":0,"files":88,"links":0,"repos":0},
{"name":"policy-error-gap-empty-which","args":["tools","which","tool","--json"],"extra_path":[],"env":{},"dirs":0,"files":88,"links":0,"repos":0},
{"name":"policy-error-installed-from-bad-coverage","args":["tools","coverage"],"extra_path":[],"env":{},"dirs":0,"files":89,"links":0,"repos":0},
{"name":"policy-error-installed-from-bad-which","args":["tools","which","tool","--json"],"extra_path":[],"env":{},"dirs":0,"files":89,"links":0,"repos":0},
{"name":"policy-error-exempt-table-coverage","args":["tools","coverage"],"extra_path":[],"env":{},"dirs":0,"files":90,"links":0,"repos":0},
{"name":"policy-error-exempt-table-which","args":["tools","which","tool","--json"],"extra_path":[],"env":{},"dirs":0,"files":90,"links":0,"repos":0},
{"name":"policy-error-exempt-key-coverage","args":["tools","coverage"],"extra_path":[],"env":{},"dirs":0,"files":91,"links":0,"repos":0},
{"name":"policy-error-exempt-key-which","args":["tools","which","tool","--json"],"extra_path":[],"env":{},"dirs":0,"files":91,"links":0,"repos":0},
{"name":"policy-error-exempt-overlap-coverage","args":["tools","coverage"],"extra_path":[],"env":{},"dirs":0,"files":92,"links":0,"repos":0},
{"name":"policy-error-exempt-overlap-which","args":["tools","which","tool","--json"],"extra_path":[],"env":{},"dirs":0,"files":92,"links":0,"repos":0},
{"name":"policy-error-maintainer-blank-coverage","args":["tools","coverage"],"extra_path":[],"env":{},"dirs":0,"files":93,"links":0,"repos":0},
{"name":"policy-error-maintainer-blank-which","args":["tools","which","tool","--json"],"extra_path":[],"env":{},"dirs":0,"files":93,"links":0,"repos":0},
{"name":"policy-error-procedure-type-coverage","args":["tools","coverage"],"extra_path":[],"env":{},"dirs":0,"files":94,"links":0,"repos":0},
{"name":"policy-error-procedure-type-which","args":["tools","which","tool","--json"],"extra_path":[],"env":{},"dirs":0,"files":94,"links":0,"repos":0},
{"name":"policy-error-manifest-path-coverage","args":["tools","coverage"],"extra_path":[],"env":{},"dirs":0,"files":95,"links":0,"repos":0},
{"name":"policy-error-manifest-path-which","args":["tools","which","tool","--json"],"extra_path":[],"env":{},"dirs":0,"files":95,"links":0,"repos":0},
{"name":"catalog-error-absent-coverage","args":["tools","coverage"],"extra_path":[],"env":{},"dirs":0,"files":96,"links":0,"repos":0},
{"name":"catalog-error-absent-which","args":["tools","which","tool"],"extra_path":[],"env":{},"dirs":0,"files":96,"links":0,"repos":0},
{"name":"catalog-error-syntax-coverage","args":["tools","coverage"],"extra_path":[],"env":{},"dirs":0,"files":97,"links":0,"repos":0},
{"name":"catalog-error-syntax-which","args":["tools","which","tool"],"extra_path":[],"env":{},"dirs":0,"files":97,"links":0,"repos":0},
{"name":"catalog-error-version-coverage","args":["tools","coverage"],"extra_path":[],"env":{},"dirs":0,"files":98,"links":0,"repos":0},
{"name":"catalog-error-version-which","args":["tools","which","tool"],"extra_path":[],"env":{},"dirs":0,"files":98,"links":0,"repos":0},
{"name":"catalog-error-no-workspace-coverage","args":["tools","coverage"],"extra_path":[],"env":{},"dirs":0,"files":99,"links":0,"repos":0},
{"name":"catalog-error-no-workspace-which","args":["tools","which","tool"],"extra_path":[],"env":{},"dirs":0,"files":99,"links":0,"repos":0},
{"name":"catalog-error-unknown-tag-coverage","args":["tools","coverage"],"extra_path":[],"env":{},"dirs":0,"files":100,"links":0,"repos":0},
{"name":"catalog-error-unknown-tag-which","args":["tools","which","tool"],"extra_path":[],"env":{},"dirs":0,"files":100,"links":0,"repos":0},
{"name":"catalog-error-no-primary-coverage","args":["tools","coverage"],"extra_path":[],"env":{},"dirs":0,"files":101,"links":0,"repos":0},
{"name":"catalog-error-no-primary-which","args":["tools","which","tool"],"extra_path":[],"env":{},"dirs":0,"files":101,"links":0,"repos":0},
{"name":"catalog-error-duplicate-tag-coverage","args":["tools","coverage"],"extra_path":[],"env":{},"dirs":0,"files":102,"links":0,"repos":0},
{"name":"catalog-error-duplicate-tag-which","args":["tools","which","tool"],"extra_path":[],"env":{},"dirs":0,"files":102,"links":0,"repos":0},
{"name":"catalog-error-no-repos-coverage","args":["tools","coverage"],"extra_path":[],"env":{},"dirs":0,"files":103,"links":0,"repos":0},
{"name":"catalog-error-no-repos-which","args":["tools","which","tool"],"extra_path":[],"env":{},"dirs":0,"files":103,"links":0,"repos":0},
{"name":"catalog-error-relative-root-coverage","args":["tools","coverage"],"extra_path":[],"env":{},"dirs":0,"files":104,"links":0,"repos":0},
{"name":"catalog-error-relative-root-which","args":["tools","which","tool"],"extra_path":[],"env":{},"dirs":0,"files":104,"links":0,"repos":0}
],
"dirs":[
[{"path":"work","mode":1517},{"path":"fleet","mode":1517},{"path":"home","mode":1517},{"path":"fleet/policy","mode":1517},{"path":"home/.local","mode":1517},{"path":"home/.local/bin","mode":1517}],
[{"path":"elsewhere","mode":1517},{"path":"work","mode":1517},{"path":"fleet","mode":1517},{"path":"home","mode":1517},{"path":"fleet/policy","mode":1517},{"path":"home/.local","mode":1517},{"path":"home/.local/bin","mode":1517}],
[{"path":"work","mode":1517},{"path":"fleet","mode":1517},{"path":"home","mode":1517},{"path":"work/tool","mode":1517},{"path":"work/tool/bin","mode":1517},{"path":"fleet/policy","mode":1517},{"path":"home/.local","mode":1517},{"path":"home/.local/bin","mode":1517}],
[{"path":"work","mode":1517},{"path":"fleet","mode":1517},{"path":"home","mode":1517},{"path":"work/tool","mode":1517},{"path":"fleet/policy","mode":1517},{"path":"home/.local","mode":1517},{"path":"home/.local/bin","mode":1517}],
[{"path":"elsewhere","mode":1517},{"path":"work","mode":1517},{"path":"fleet","mode":1517},{"path":"home","mode":1517},{"path":"work/tool","mode":1517},{"path":"fleet/policy","mode":1517},{"path":"home/.local","mode":1517},{"path":"home/.local/bin","mode":1517}],
[{"path":"work","mode":1517},{"path":"fleet","mode":1517},{"path":"home","mode":1517},{"path":"work/elsewhere","mode":1517},{"path":"fleet/policy","mode":1517},{"path":"home/.local","mode":1517},{"path":"home/.local/bin","mode":1517}],
[{"path":"work","mode":1517},{"path":"fleet","mode":1517},{"path":"home","mode":1517},{"path":"work/other","mode":1517},{"path":"work/other/helper","mode":1517},{"path":"fleet/policy","mode":1517},{"path":"home/.local","mode":1517},{"path":"home/.local/state","mode":1517},{"path":"home/.local/bin","mode":1517},{"path":"home/.local/state/sync","mode":1517}],
[{"path":"work","mode":1517},{"path":"fleet","mode":1517},{"path":"home","mode":1517},{"path":"work/tool","mode":1517},{"path":"work/foreign","mode":1517},{"path":"work/tool/bin","mode":1517},{"path":"work/foreign/bin","mode":1517},{"path":"fleet/policy","mode":1517},{"path":"home/.local","mode":1517},{"path":"home/.local/bin","mode":1517}],
[{"path":"work","mode":1517},{"path":"fleet","mode":1517},{"path":"home","mode":1517},{"path":"work/bare","mode":1517},{"path":"work/tool","mode":1517},{"path":"work/bare/bin","mode":1517},{"path":"work/tool/bin","mode":1517},{"path":"fleet/policy","mode":1517},{"path":"home/.local","mode":1517},{"path":"home/.local/bin","mode":1517}],
[{"path":"work","mode":1517},{"path":"fleet","mode":1517},{"path":"home","mode":1517},{"path":"work/tool","mode":1517},{"path":"work/tool/bin","mode":1517},{"path":"fleet/policy","mode":1517},{"path":"home/.local","mode":1517},{"path":"home/.local/state","mode":1517},{"path":"home/.local/bin","mode":1517},{"path":"home/.local/state/sync","mode":1517},{"path":"home/.local/state/dl","mode":1517}],
[{"path":"work","mode":1517},{"path":"fleet","mode":1517},{"path":"home","mode":1517},{"path":"work/tool","mode":1517},{"path":"work/tool/bin","mode":1517},{"path":"fleet/policy","mode":1517},{"path":"home/.local","mode":1517},{"path":"home/.local/state","mode":1517},{"path":"home/.local/bin","mode":1517},{"path":"home/.local/state/sync","mode":1517}],
[{"path":"work","mode":1517},{"path":"fleet","mode":1517},{"path":"home","mode":1517},{"path":"work/tool","mode":1517},{"path":"work/tool/bin","mode":1517},{"path":"fleet/policy","mode":1517},{"path":"home/other","mode":1517},{"path":"home/.local","mode":1517},{"path":"home/.local/state","mode":1517},{"path":"home/.local/bin","mode":1517},{"path":"home/.local/state/sync","mode":1517}],
[{"path":"work","mode":1517},{"path":"fleet","mode":1517},{"path":"home","mode":1517},{"path":"work/tool","mode":1517},{"path":"work/tool/bin","mode":1517},{"path":"fleet/policy","mode":1517},{"path":"home/.local","mode":1517},{"path":"home/.local/state","mode":1517},{"path":"home/.local/bin","mode":1517},{"path":"home/.local/share","mode":1517},{"path":"home/.local/state/sync","mode":1517},{"path":"home/.local/state/dl","mode":1517},{"path":"home/.local/share/tool-bundle","mode":1517},{"path":"home/.local/share/tool-bundle/lib","mode":1517},{"path":"home/.local/share/tool-bundle/bin","mode":1517}],
[{"path":"work","mode":1517},{"path":"fleet","mode":1517},{"path":"home","mode":1517},{"path":"work/tool","mode":1517},{"path":"work/tool/bin","mode":1517},{"path":"fleet/policy","mode":1517},{"path":"home/.local","mode":1517},{"path":"home/.local/state","mode":1517},{"path":"home/.local/bin","mode":1517},{"path":"home/.local/state/dl","mode":1517}],
[{"path":"work","mode":1517},{"path":"fleet","mode":1517},{"path":"home","mode":1517},{"path":"shadow","mode":1517},{"path":"work/tool","mode":1517},{"path":"work/tool/bin","mode":1517},{"path":"fleet/policy","mode":1517},{"path":"home/.local","mode":1517},{"path":"home/.local/bin","mode":1517}],
[{"path":"work","mode":1517},{"path":"fleet","mode":1517},{"path":"elsewhere-bin","mode":1517},{"path":"home","mode":1517},{"path":"work/tool","mode":1517},{"path":"work/tool/bin","mode":1517},{"path":"fleet/policy","mode":1517},{"path":"home/.local","mode":1517},{"path":"home/.local/bin","mode":1517}],
[{"path":"work","mode":1517},{"path":"fleet","mode":1517},{"path":"home","mode":1517},{"path":"work/tool","mode":1517},{"path":"work/tool/bin","mode":1517},{"path":"fleet/policy","mode":1517},{"path":"home/.alt","mode":1517},{"path":"home/.local","mode":1517},{"path":"home/.alt/bin","mode":1517},{"path":"home/.local/state","mode":1517},{"path":"home/.local/bin","mode":1517},{"path":"home/.local/state/sync","mode":1517}],
[{"path":"dirs","mode":1517},{"path":"work","mode":1517},{"path":"dangling","mode":1517},{"path":"fleet","mode":1517},{"path":"noise","mode":1517},{"path":"home","mode":1517},{"path":"dirs/tool","mode":1517},{"path":"work/tool","mode":1517},{"path":"work/tool/bin","mode":1517},{"path":"fleet/policy","mode":1517},{"path":"home/.local","mode":1517},{"path":"home/.local/bin","mode":1517}],
[{"path":"work","mode":1517},{"path":"state","mode":1517},{"path":"fleet","mode":1517},{"path":"home","mode":1517},{"path":"work/tool","mode":1517},{"path":"work/tool/bin","mode":1517},{"path":"state/dl","mode":1517},{"path":"fleet/policy","mode":1517},{"path":"home/.local","mode":1517},{"path":"home/.local/state","mode":1517},{"path":"home/.local/bin","mode":1517},{"path":"home/.local/state/sync","mode":1517}],
[{"path":"work","mode":1517},{"path":"fleet","mode":1517},{"path":"home","mode":1517},{"path":"work/usr","mode":1517},{"path":"work/usr/tools","mode":1517},{"path":"fleet/policy","mode":1517},{"path":"home/.local","mode":1517},{"path":"home/.local/bin","mode":1517}],
[{"path":"work","mode":1517},{"path":"fleet","mode":1517},{"path":"home","mode":1517},{"path":"work/usr","mode":1517},{"path":"work/usr/tools","mode":1517},{"path":"work/usr/tools/installer.py","mode":1517},{"path":"fleet/policy","mode":1517},{"path":"home/.local","mode":1517},{"path":"home/.local/bin","mode":1517}],
[{"path":"work","mode":1517},{"path":"fleet","mode":1517},{"path":"home","mode":1517},{"path":"real-usr","mode":1517},{"path":"fleet/policy","mode":1517},{"path":"home/.local","mode":1517},{"path":"home/.local/bin","mode":1517},{"path":"real-usr/tools","mode":1517}]
],
"files":[
[{"path":"gitconfig","mode":420,"text":0},{"path":"fleet/catalog.toml","mode":420,"text":1},{"path":"fleet/policy/owned-tools.toml","mode":420,"text":2}],
[{"path":"gitconfig","mode":420,"text":0},{"path":"elsewhere/outside-tool","mode":493,"text":3},{"path":"fleet/catalog.toml","mode":420,"text":1},{"path":"fleet/policy/owned-tools.toml","mode":420,"text":2}],
[{"path":"gitconfig","mode":420,"text":0},{"path":"work/tool/README.md","mode":420,"text":4},{"path":"work/tool/bin/tool","mode":493,"text":5},{"path":"fleet/catalog.toml","mode":420,"text":1},{"path":"fleet/policy/owned-tools.toml","mode":420,"text":2}],
[{"path":"gitconfig","mode":420,"text":0},{"path":"work/tool/README.md","mode":420,"text":4},{"path":"work/tool/bin/tool","mode":493,"text":3},{"path":"fleet/catalog.toml","mode":420,"text":1},{"path":"fleet/policy/owned-tools.toml","mode":420,"text":2}],
[{"path":"gitconfig","mode":420,"text":0},{"path":"work/elsewhere/README.md","mode":420,"text":4},{"path":"fleet/catalog.toml","mode":420,"text":1},{"path":"fleet/policy/owned-tools.toml","mode":420,"text":2}],
[{"path":"gitconfig","mode":420,"text":0},{"path":"work/other/helper/README.md","mode":420,"text":4},{"path":"fleet/catalog.toml","mode":420,"text":1},{"path":"fleet/policy/owned-tools.toml","mode":420,"text":2},{"path":"home/.local/state/sync/dl-owned.verified.json","mode":420,"text":6},{"path":"home/.local/bin/helper","mode":493,"text":3}],
[{"path":"gitconfig","mode":420,"text":0},{"path":"work/tool/README.md","mode":420,"text":4},{"path":"work/tool/bin/tool","mode":493,"text":7},{"path":"fleet/catalog.toml","mode":420,"text":1},{"path":"fleet/policy/owned-tools.toml","mode":420,"text":2}],
[{"path":"gitconfig","mode":420,"text":0},{"path":"work/tool/README.md","mode":420,"text":4},{"path":"work/tool/bin/extra","mode":493,"text":3},{"path":"work/tool/bin/tool","mode":493,"text":5},{"path":"fleet/catalog.toml","mode":420,"text":1},{"path":"fleet/policy/owned-tools.toml","mode":420,"text":2}],
[{"path":"gitconfig","mode":420,"text":0},{"path":"work/tool/README.md","mode":420,"text":4},{"path":"work/tool/bin/tool","mode":493,"text":5},{"path":"work/foreign/bin/tool","mode":493,"text":3},{"path":"fleet/catalog.toml","mode":420,"text":1},{"path":"fleet/policy/owned-tools.toml","mode":420,"text":2}],
[{"path":"gitconfig","mode":420,"text":0},{"path":"work/bare/bin/tool","mode":493,"text":3},{"path":"work/tool/README.md","mode":420,"text":4},{"path":"work/tool/bin/tool","mode":493,"text":5},{"path":"fleet/catalog.toml","mode":420,"text":1},{"path":"fleet/policy/owned-tools.toml","mode":420,"text":2}],
[{"path":"gitconfig","mode":420,"text":0},{"path":"work/tool/README.md","mode":420,"text":4},{"path":"work/tool/bin/tool","mode":493,"text":5},{"path":"fleet/catalog.toml","mode":420,"text":1},{"path":"fleet/policy/owned-tools.toml","mode":420,"text":2},{"path":"home/.local/state/sync/dl-owned.verified.json","mode":420,"text":8},{"path":"home/.local/state/dl/tool","mode":420,"text":9},{"path":"home/.local/bin/tool","mode":493,"text":10}],
[{"path":"gitconfig","mode":420,"text":0},{"path":"work/tool/README.md","mode":420,"text":4},{"path":"work/tool/bin/tool","mode":493,"text":5},{"path":"fleet/catalog.toml","mode":420,"text":1},{"path":"fleet/policy/owned-tools.toml","mode":420,"text":2},{"path":"home/.local/state/sync/dl-owned.verified.json","mode":420,"text":8},{"path":"home/.local/state/dl/tool","mode":420,"text":11},{"path":"home/.local/bin/tool","mode":493,"text":10}],
[{"path":"gitconfig","mode":420,"text":0},{"path":"work/tool/README.md","mode":420,"text":4},{"path":"work/tool/bin/tool","mode":493,"text":5},{"path":"fleet/catalog.toml","mode":420,"text":1},{"path":"fleet/policy/owned-tools.toml","mode":420,"text":2},{"path":"home/.local/state/sync/dl-owned.verified.json","mode":420,"text":8},{"path":"home/.local/bin/tool","mode":493,"text":10}],
[{"path":"gitconfig","mode":420,"text":0},{"path":"work/tool/README.md","mode":420,"text":4},{"path":"work/tool/bin/tool","mode":493,"text":5},{"path":"fleet/catalog.toml","mode":420,"text":1},{"path":"fleet/policy/owned-tools.toml","mode":420,"text":2},{"path":"home/.local/state/sync/dl-owned.verified.json","mode":420,"text":8},{"path":"home/.local/state/dl/tool","mode":420,"text":12},{"path":"home/.local/bin/tool","mode":493,"text":10}],
[{"path":"gitconfig","mode":420,"text":0},{"path":"work/tool/README.md","mode":420,"text":4},{"path":"work/tool/bin/tool","mode":493,"text":5},{"path":"fleet/catalog.toml","mode":420,"text":1},{"path":"fleet/policy/owned-tools.toml","mode":420,"text":2},{"path":"home/.local/state/sync/dl-owned.verified.json","mode":420,"text":8},{"path":"home/.local/bin/tool","mode":493,"text":13}],
[{"path":"gitconfig","mode":420,"text":0},{"path":"work/tool/README.md","mode":420,"text":4},{"path":"work/tool/bin/tool","mode":493,"text":5},{"path":"fleet/catalog.toml","mode":420,"text":1},{"path":"fleet/policy/owned-tools.toml","mode":420,"text":2},{"path":"home/.local/bin/tool","mode":493,"text":3}],
[{"path":"gitconfig","mode":420,"text":0},{"path":"work/tool/README.md","mode":420,"text":4},{"path":"work/tool/bin/tool","mode":493,"text":5},{"path":"fleet/catalog.toml","mode":420,"text":1},{"path":"fleet/policy/owned-tools.toml","mode":420,"text":2},{"path":"home/other/else","mode":493,"text":3},{"path":"home/.local/state/sync/dl-owned.verified.json","mode":420,"text":14},{"path":"home/.local/bin/tool","mode":493,"text":3}],
[{"path":"gitconfig","mode":420,"text":0},{"path":"work/tool/README.md","mode":420,"text":4},{"path":"work/tool/bin/tool","mode":493,"text":5},{"path":"fleet/catalog.toml","mode":420,"text":1},{"path":"fleet/policy/owned-tools.toml","mode":420,"text":2},{"path":"home/.local/state/sync/real.json","mode":420,"text":8},{"path":"home/.local/bin/tool","mode":493,"text":10}],
[{"path":"gitconfig","mode":420,"text":0},{"path":"work/tool/README.md","mode":420,"text":4},{"path":"work/tool/bin/tool","mode":493,"text":5},{"path":"fleet/catalog.toml","mode":420,"text":1},{"path":"fleet/policy/owned-tools.toml","mode":420,"text":2},{"path":"home/.local/state/sync/dl-owned.verified.json","mode":420,"text":15},{"path":"home/.local/bin/tool","mode":493,"text":3}],
[{"path":"gitconfig","mode":420,"text":0},{"path":"work/tool/README.md","mode":420,"text":4},{"path":"work/tool/bin/tool","mode":493,"text":5},{"path":"fleet/catalog.toml","mode":420,"text":1},{"path":"fleet/policy/owned-tools.toml","mode":420,"text":2},{"path":"home/.local/state/sync/dl-owned.verified.json","mode":420,"text":16},{"path":"home/.local/bin/tool","mode":493,"text":3}],
[{"path":"gitconfig","mode":420,"text":0},{"path":"work/tool/README.md","mode":420,"text":4},{"path":"work/tool/bin/tool","mode":493,"text":5},{"path":"fleet/catalog.toml","mode":420,"text":1},{"path":"fleet/policy/owned-tools.toml","mode":420,"text":2},{"path":"home/.local/state/sync/dl-owned.verified.json","mode":420,"text":17},{"path":"home/.local/bin/tool","mode":493,"text":3}],
[{"path":"gitconfig","mode":420,"text":0},{"path":"work/tool/README.md","mode":420,"text":4},{"path":"work/tool/bin/tool","mode":493,"text":5},{"path":"fleet/catalog.toml","mode":420,"text":1},{"path":"fleet/policy/owned-tools.toml","mode":420,"text":2},{"path":"home/.local/state/sync/dl-owned.verified.json","mode":420,"text":18},{"path":"home/.local/bin/tool","mode":493,"text":3}],
[{"path":"gitconfig","mode":420,"text":0},{"path":"work/tool/README.md","mode":420,"text":4},{"path":"work/tool/bin/tool","mode":493,"text":5},{"path":"fleet/catalog.toml","mode":420,"text":1},{"path":"fleet/policy/owned-tools.toml","mode":420,"text":2},{"path":"home/.local/state/sync/dl-owned.verified.json","mode":420,"text":19},{"path":"home/.local/state/dl/tool","mode":420,"text":20},{"path":"home/.local/share/tool-bundle/lib/data","mode":420,"text":21},{"path":"home/.local/share/tool-bundle/bin/tool","mode":493,"text":22}],
[{"path":"gitconfig","mode":420,"text":0},{"path":"work/tool/README.md","mode":420,"text":4},{"path":"work/tool/bin/tool","mode":493,"text":5},{"path":"fleet/catalog.toml","mode":420,"text":1},{"path":"fleet/policy/owned-tools.toml","mode":420,"text":2},{"path":"home/.local/state/sync/dl-owned.verified.json","mode":420,"text":23},{"path":"home/.local/state/dl/tool","mode":420,"text":20},{"path":"home/.local/share/tool-bundle/lib/data","mode":420,"text":24},{"path":"home/.local/share/tool-bundle/bin/tool","mode":493,"text":22}],
[{"path":"gitconfig","mode":420,"text":0},{"path":"work/tool/README.md","mode":420,"text":4},{"path":"work/tool/bin/tool","mode":493,"text":5},{"path":"fleet/catalog.toml","mode":420,"text":1},{"path":"fleet/policy/owned-tools.toml","mode":420,"text":2},{"path":"home/.local/state/sync/dl-owned.verified.json","mode":420,"text":25},{"path":"home/.local/state/dl/tool","mode":420,"text":20},{"path":"home/.local/share/tool-bundle/lib/data","mode":420,"text":21},{"path":"home/.local/share/tool-bundle/bin/tool","mode":493,"text":22}],
[{"path":"gitconfig","mode":420,"text":0},{"path":"work/tool/README.md","mode":420,"text":4},{"path":"work/tool/bin/tool","mode":493,"text":5},{"path":"fleet/catalog.toml","mode":420,"text":1},{"path":"fleet/policy/owned-tools.toml","mode":420,"text":2},{"path":"home/.local/state/dl/tool-record","mode":420,"text":26},{"path":"home/.local/bin/tool-record","mode":493,"text":27}],
[{"path":"gitconfig","mode":420,"text":0},{"path":"work/tool/README.md","mode":420,"text":4},{"path":"work/tool/bin/tool","mode":493,"text":5},{"path":"fleet/catalog.toml","mode":420,"text":1},{"path":"fleet/policy/owned-tools.toml","mode":420,"text":2},{"path":"home/.local/state/dl/tool-record","mode":420,"text":28},{"path":"home/.local/bin/tool-record","mode":493,"text":27}],
[{"path":"gitconfig","mode":420,"text":0},{"path":"work/tool/README.md","mode":420,"text":4},{"path":"work/tool/bin/tool","mode":493,"text":5},{"path":"fleet/catalog.toml","mode":420,"text":1},{"path":"fleet/policy/owned-tools.toml","mode":420,"text":2},{"path":"home/.local/state/dl/tool-record","mode":420,"text":29},{"path":"home/.local/bin/tool-record","mode":493,"text":27}],
[{"path":"gitconfig","mode":420,"text":0},{"path":"work/tool/README.md","mode":420,"text":4},{"path":"work/tool/bin/tool","mode":493,"text":5},{"path":"fleet/catalog.toml","mode":420,"text":1},{"path":"fleet/policy/owned-tools.toml","mode":420,"text":2},{"path":"home/.local/state/dl/tool-record","mode":420,"text":30},{"path":"home/.local/bin/tool-record","mode":493,"text":27}],
[{"path":"gitconfig","mode":420,"text":0},{"path":"work/tool/README.md","mode":420,"text":4},{"path":"work/tool/bin/tool","mode":493,"text":5},{"path":"fleet/catalog.toml","mode":420,"text":1},{"path":"fleet/policy/owned-tools.toml","mode":420,"text":2},{"path":"home/.local/state/dl/tool-record","mode":420,"text":31},{"path":"home/.local/bin/tool-record","mode":493,"text":27}],
[{"path":"gitconfig","mode":420,"text":0},{"path":"work/tool/README.md","mode":420,"text":4},{"path":"work/tool/bin/tool","mode":493,"text":5},{"path":"fleet/catalog.toml","mode":420,"text":1},{"path":"fleet/policy/owned-tools.toml","mode":420,"text":2},{"path":"home/.local/bin/tool-record","mode":493,"text":27}],
[{"path":"gitconfig","mode":420,"text":0},{"path":"work/tool/README.md","mode":420,"text":4},{"path":"work/tool/bin/tool","mode":493,"text":5},{"path":"fleet/catalog.toml","mode":420,"text":1},{"path":"fleet/policy/owned-tools.toml","mode":420,"text":2},{"path":"home/.local/state/dl/tool-record","mode":420,"text":32},{"path":"home/.local/bin/tool-record","mode":493,"text":27}],
[{"path":"gitconfig","mode":420,"text":0},{"path":"work/tool/README.md","mode":420,"text":4},{"path":"work/tool/bin/tool","mode":493,"text":5},{"path":"fleet/catalog.toml","mode":420,"text":1},{"path":"fleet/policy/owned-tools.toml","mode":420,"text":2},{"path":"home/.local/state/sync/dl-owned.verified.json","mode":420,"text":33},{"path":"home/.local/bin/tool-up","mode":493,"text":3}],
[{"path":"gitconfig","mode":420,"text":0},{"path":"work/tool/README.md","mode":420,"text":4},{"path":"work/tool/bin/tool","mode":493,"text":5},{"path":"fleet/catalog.toml","mode":420,"text":1},{"path":"fleet/policy/owned-tools.toml","mode":420,"text":2},{"path":"shadow/tool","mode":493,"text":3}],
[{"path":"gitconfig","mode":420,"text":0},{"path":"work/tool/README.md","mode":420,"text":4},{"path":"work/tool/bin/tool","mode":493,"text":5},{"path":"fleet/catalog.toml","mode":420,"text":1},{"path":"fleet/policy/owned-tools.toml","mode":420,"text":2},{"path":"elsewhere-bin/tool","mode":493,"text":3}],
[{"path":"gitconfig","mode":420,"text":0},{"path":"work/tool/README.md","mode":420,"text":4},{"path":"work/tool/bin/tool","mode":493,"text":5},{"path":"fleet/catalog.toml","mode":420,"text":1},{"path":"fleet/policy/owned-tools.toml","mode":420,"text":2},{"path":"home/.alt/bin/tool-alt","mode":493,"text":3},{"path":"home/.local/state/sync/dl-owned.verified.json","mode":420,"text":34}],
[{"path":"gitconfig","mode":420,"text":0},{"path":"work/tool/README.md","mode":420,"text":4},{"path":"work/tool/bin/tool","mode":493,"text":5},{"path":"fleet/catalog.toml","mode":420,"text":1},{"path":"fleet/policy/owned-tools.toml","mode":420,"text":2},{"path":"noise/tool","mode":420,"text":35}],
[{"path":"gitconfig","mode":420,"text":0},{"path":"work/tool/README.md","mode":420,"text":4},{"path":"work/tool/bin/tool","mode":493,"text":5},{"path":"state/dl/tool","mode":420,"text":36},{"path":"fleet/catalog.toml","mode":420,"text":1},{"path":"fleet/policy/owned-tools.toml","mode":420,"text":2},{"path":"home/.local/state/sync/dl-owned.verified.json","mode":420,"text":37},{"path":"home/.local/bin/tool","mode":493,"text":3}],
[{"path":"gitconfig","mode":420,"text":0},{"path":"fleet/catalog.toml","mode":420,"text":38},{"path":"fleet/policy/owned-tools.toml","mode":420,"text":2}],
[{"path":"gitconfig","mode":420,"text":0},{"path":"fleet/catalog.toml","mode":420,"text":39},{"path":"fleet/policy/owned-tools.toml","mode":420,"text":2}],
[{"path":"gitconfig","mode":420,"text":0},{"path":"fleet/catalog.toml","mode":420,"text":40},{"path":"fleet/policy/owned-tools.toml","mode":420,"text":2}],
[{"path":"gitconfig","mode":420,"text":0},{"path":"fleet/catalog.toml","mode":420,"text":1},{"path":"fleet/policy/owned-tools.toml","mode":420,"text":41}],
[{"path":"gitconfig","mode":420,"text":0},{"path":"fleet/catalog.toml","mode":420,"text":1},{"path":"fleet/policy/owned-tools.toml","mode":420,"text":42}],
[{"path":"gitconfig","mode":420,"text":0},{"path":"fleet/catalog.toml","mode":420,"text":1},{"path":"fleet/policy/owned-tools.toml","mode":420,"text":43}],
[{"path":"gitconfig","mode":420,"text":0},{"path":"fleet/catalog.toml","mode":420,"text":1},{"path":"fleet/policy/owned-tools.toml","mode":420,"text":44}],
[{"path":"gitconfig","mode":420,"text":0},{"path":"fleet/catalog.toml","mode":420,"text":45},{"path":"fleet/policy/owned-tools.toml","mode":420,"text":2}],
[{"path":"gitconfig","mode":420,"text":0},{"path":"fleet/catalog.toml","mode":420,"text":46},{"path":"fleet/policy/owned-tools.toml","mode":420,"text":47}],
[{"path":"gitconfig","mode":420,"text":0},{"path":"fleet/catalog.toml","mode":420,"text":1},{"path":"fleet/policy/owned-tools.toml","mode":420,"text":48}],
[{"path":"gitconfig","mode":420,"text":0},{"path":"work/usr/tools/installer.py","mode":420,"text":49},{"path":"fleet/catalog.toml","mode":420,"text":50},{"path":"fleet/policy/owned-tools.toml","mode":420,"text":51}],
[{"path":"gitconfig","mode":420,"text":0},{"path":"work/usr/tools/installer.py","mode":420,"text":52},{"path":"fleet/catalog.toml","mode":420,"text":50},{"path":"fleet/policy/owned-tools.toml","mode":420,"text":51}],
[{"path":"gitconfig","mode":420,"text":0},{"path":"work/usr/tools/installer.py","mode":420,"text":32},{"path":"fleet/catalog.toml","mode":420,"text":50},{"path":"fleet/policy/owned-tools.toml","mode":420,"text":51}],
[{"path":"gitconfig","mode":420,"text":0},{"path":"fleet/catalog.toml","mode":420,"text":50},{"path":"fleet/policy/owned-tools.toml","mode":420,"text":51}],
[{"path":"gitconfig","mode":420,"text":0},{"path":"work/usr/tools/installer.py","mode":420,"text":49},{"path":"fleet/catalog.toml","mode":420,"text":1},{"path":"fleet/policy/owned-tools.toml","mode":420,"text":51}],
[{"path":"gitconfig","mode":420,"text":0},{"path":"fleet/catalog.toml","mode":420,"text":50},{"path":"fleet/policy/owned-tools.toml","mode":420,"text":51},{"path":"real-usr/tools/installer.py","mode":420,"text":49}],
[{"path":"gitconfig","mode":420,"text":0},{"path":"work/usr/tools/installer.py","mode":420,"base64":"//4gPSAx"},{"path":"fleet/catalog.toml","mode":420,"text":50},{"path":"fleet/policy/owned-tools.toml","mode":420,"text":51}],
[{"path":"gitconfig","mode":420,"text":0},{"path":"fleet/catalog.toml","mode":420,"text":1},{"path":"fleet/policy/real.toml","mode":420,"text":2}],
[{"path":"gitconfig","mode":420,"text":0},{"path":"fleet/catalog.toml","mode":420,"text":1}],
[{"path":"gitconfig","mode":420,"text":0},{"path":"fleet/catalog.toml","mode":420,"text":1},{"path":"fleet/policy/owned-tools.toml","mode":420,"text":53}],
[{"path":"gitconfig","mode":420,"text":0},{"path":"fleet/catalog.toml","mode":420,"text":1},{"path":"fleet/policy/owned-tools.toml","mode":420,"text":54}],
[{"path":"gitconfig","mode":420,"text":0},{"path":"fleet/catalog.toml","mode":420,"text":1},{"path":"fleet/policy/owned-tools.toml","mode":420,"text":55}],
[{"path":"gitconfig","mode":420,"text":0},{"path":"fleet/catalog.toml","mode":420,"text":1},{"path":"fleet/policy/owned-tools.toml","mode":420,"text":56}],
[{"path":"gitconfig","mode":420,"text":0},{"path":"fleet/catalog.toml","mode":420,"text":1},{"path":"fleet/policy/owned-tools.toml","mode":420,"text":57}],
[{"path":"gitconfig","mode":420,"text":0},{"path":"fleet/catalog.toml","mode":420,"text":1},{"path":"fleet/policy/owned-tools.toml","mode":420,"text":58}],
[{"path":"gitconfig","mode":420,"text":0},{"path":"fleet/catalog.toml","mode":420,"text":1},{"path":"fleet/policy/owned-tools.toml","mode":420,"text":59}],
[{"path":"gitconfig","mode":420,"text":0},{"path":"fleet/catalog.toml","mode":420,"text":1},{"path":"fleet/policy/owned-tools.toml","mode":420,"text":60}],
[{"path":"gitconfig","mode":420,"text":0},{"path":"fleet/catalog.toml","mode":420,"text":1},{"path":"fleet/policy/owned-tools.toml","mode":420,"text":61}],
[{"path":"gitconfig","mode":420,"text":0},{"path":"fleet/catalog.toml","mode":420,"text":1},{"path":"fleet/policy/owned-tools.toml","mode":420,"text":62}],
[{"path":"gitconfig","mode":420,"text":0},{"path":"fleet/catalog.toml","mode":420,"text":1},{"path":"fleet/policy/owned-tools.toml","mode":420,"text":63}],
[{"path":"gitconfig","mode":420,"text":0},{"path":"fleet/catalog.toml","mode":420,"text":1},{"path":"fleet/policy/owned-tools.toml","mode":420,"text":64}],
[{"path":"gitconfig","mode":420,"text":0},{"path":"fleet/catalog.toml","mode":420,"text":1},{"path":"fleet/policy/owned-tools.toml","mode":420,"text":65}],
[{"path":"gitconfig","mode":420,"text":0},{"path":"fleet/catalog.toml","mode":420,"text":1},{"path":"fleet/policy/owned-tools.toml","mode":420,"text":66}],
[{"path":"gitconfig","mode":420,"text":0},{"path":"fleet/catalog.toml","mode":420,"text":1},{"path":"fleet/policy/owned-tools.toml","mode":420,"text":67}],
[{"path":"gitconfig","mode":420,"text":0},{"path":"fleet/catalog.toml","mode":420,"text":1},{"path":"fleet/policy/owned-tools.toml","mode":420,"text":68}],
[{"path":"gitconfig","mode":420,"text":0},{"path":"fleet/catalog.toml","mode":420,"text":1},{"path":"fleet/policy/owned-tools.toml","mode":420,"text":69}],
[{"path":"gitconfig","mode":420,"text":0},{"path":"fleet/catalog.toml","mode":420,"text":1},{"path":"fleet/policy/owned-tools.toml","mode":420,"text":70}],
[{"path":"gitconfig","mode":420,"text":0},{"path":"fleet/catalog.toml","mode":420,"text":1},{"path":"fleet/policy/owned-tools.toml","mode":420,"text":71}],
[{"path":"gitconfig","mode":420,"text":0},{"path":"fleet/catalog.toml","mode":420,"text":1},{"path":"fleet/policy/owned-tools.toml","mode":420,"text":72}],
[{"path":"gitconfig","mode":420,"text":0},{"path":"fleet/catalog.toml","mode":420,"text":1},{"path":"fleet/policy/owned-tools.toml","mode":420,"text":73}],
[{"path":"gitconfig","mode":420,"text":0},{"path":"fleet/catalog.toml","mode":420,"text":1},{"path":"fleet/policy/owned-tools.toml","mode":420,"text":74}],
[{"path":"gitconfig","mode":420,"text":0},{"path":"fleet/catalog.toml","mode":420,"text":1},{"path":"fleet/policy/owned-tools.toml","mode":420,"text":75}],
[{"path":"gitconfig","mode":420,"text":0},{"path":"fleet/catalog.toml","mode":420,"text":1},{"path":"fleet/policy/owned-tools.toml","mode":420,"text":76}],
[{"path":"gitconfig","mode":420,"text":0},{"path":"fleet/catalog.toml","mode":420,"text":1},{"path":"fleet/policy/owned-tools.toml","mode":420,"text":77}],
[{"path":"gitconfig","mode":420,"text":0},{"path":"fleet/catalog.toml","mode":420,"text":1},{"path":"fleet/policy/owned-tools.toml","mode":420,"text":78}],
[{"path":"gitconfig","mode":420,"text":0},{"path":"fleet/catalog.toml","mode":420,"text":1},{"path":"fleet/policy/owned-tools.toml","mode":420,"text":79}],
[{"path":"gitconfig","mode":420,"text":0},{"path":"fleet/catalog.toml","mode":420,"text":1},{"path":"fleet/policy/owned-tools.toml","mode":420,"text":80}],
[{"path":"gitconfig","mode":420,"text":0},{"path":"fleet/catalog.toml","mode":420,"text":1},{"path":"fleet/policy/owned-tools.toml","mode":420,"text":81}],
[{"path":"gitconfig","mode":420,"text":0},{"path":"fleet/catalog.toml","mode":420,"text":1},{"path":"fleet/policy/owned-tools.toml","mode":420,"text":82}],
[{"path":"gitconfig","mode":420,"text":0},{"path":"fleet/catalog.toml","mode":420,"text":1},{"path":"fleet/policy/owned-tools.toml","mode":420,"text":83}],
[{"path":"gitconfig","mode":420,"text":0},{"path":"fleet/catalog.toml","mode":420,"text":1},{"path":"fleet/policy/owned-tools.toml","mode":420,"text":84}],
[{"path":"gitconfig","mode":420,"text":0},{"path":"fleet/catalog.toml","mode":420,"text":1},{"path":"fleet/policy/owned-tools.toml","mode":420,"text":85}],
[{"path":"gitconfig","mode":420,"text":0},{"path":"fleet/catalog.toml","mode":420,"text":1},{"path":"fleet/policy/owned-tools.toml","mode":420,"text":86}],
[{"path":"gitconfig","mode":420,"text":0},{"path":"fleet/catalog.toml","mode":420,"text":1},{"path":"fleet/policy/owned-tools.toml","mode":420,"text":87}],
[{"path":"gitconfig","mode":420,"text":0},{"path":"fleet/catalog.toml","mode":420,"text":1},{"path":"fleet/policy/owned-tools.toml","mode":420,"text":88}],
[{"path":"gitconfig","mode":420,"text":0},{"path":"fleet/catalog.toml","mode":420,"text":1},{"path":"fleet/policy/owned-tools.toml","mode":420,"text":89}],
[{"path":"gitconfig","mode":420,"text":0},{"path":"fleet/catalog.toml","mode":420,"text":1},{"path":"fleet/policy/owned-tools.toml","mode":420,"text":90}],
[{"path":"gitconfig","mode":420,"text":0},{"path":"fleet/catalog.toml","mode":420,"text":1},{"path":"fleet/policy/owned-tools.toml","mode":420,"text":91}],
[{"path":"gitconfig","mode":420,"text":0},{"path":"fleet/policy/owned-tools.toml","mode":420,"text":2}],
[{"path":"gitconfig","mode":420,"text":0},{"path":"fleet/catalog.toml","mode":420,"text":92},{"path":"fleet/policy/owned-tools.toml","mode":420,"text":2}],
[{"path":"gitconfig","mode":420,"text":0},{"path":"fleet/catalog.toml","mode":420,"text":93},{"path":"fleet/policy/owned-tools.toml","mode":420,"text":2}],
[{"path":"gitconfig","mode":420,"text":0},{"path":"fleet/catalog.toml","mode":420,"text":94},{"path":"fleet/policy/owned-tools.toml","mode":420,"text":2}],
[{"path":"gitconfig","mode":420,"text":0},{"path":"fleet/catalog.toml","mode":420,"text":95},{"path":"fleet/policy/owned-tools.toml","mode":420,"text":2}],
[{"path":"gitconfig","mode":420,"text":0},{"path":"fleet/catalog.toml","mode":420,"text":96},{"path":"fleet/policy/owned-tools.toml","mode":420,"text":2}],
[{"path":"gitconfig","mode":420,"text":0},{"path":"fleet/catalog.toml","mode":420,"text":97},{"path":"fleet/policy/owned-tools.toml","mode":420,"text":2}],
[{"path":"gitconfig","mode":420,"text":0},{"path":"fleet/catalog.toml","mode":420,"text":98},{"path":"fleet/policy/owned-tools.toml","mode":420,"text":2}],
[{"path":"gitconfig","mode":420,"text":0},{"path":"fleet/catalog.toml","mode":420,"text":99},{"path":"fleet/policy/owned-tools.toml","mode":420,"text":2}]
],
"links":[
[],
[{"path":"work/tool/.git","target":"<ROOT>/elsewhere"}],
[{"path":"work/tool","target":"<ROOT>/work/elsewhere"}],
[{"path":"home/.local/bin/tool","target":"<ROOT>/work/tool/bin/tool"}],
[{"path":"home/.local/bin/tool","target":"<ROOT>/work/tool/bin/extra"}],
[{"path":"home/.local/bin/tool","target":"<ROOT>/work/foreign/bin/tool"}],
[{"path":"home/.local/bin/tool","target":"<ROOT>/work/bare/bin/tool"}],
[{"path":"home/.local/state/sync/dl-owned.verified.json","target":"<ROOT>/home/.local/state/sync/real.json"}],
[{"path":"home/.local/bin/tool","target":"<ROOT>/home/.local/share/tool-bundle/bin/tool"},{"path":"home/.local/share/tool-bundle/lib/link","target":"data"}],
[{"path":"dangling/tool","target":"<ROOT>/nowhere"},{"path":"home/.local/bin/tool","target":"<ROOT>/work/tool/bin/tool"}],
[{"path":"work/usr","target":"<ROOT>/real-usr"}],
[{"path":"fleet/policy/owned-tools.toml","target":"<ROOT>/fleet/policy/real.toml"}]
],
"repos":[
[],
[{"path":"work/tool","tracked":[{"path":"README.md","text":4,"mode":420},{"path":"bin/tool","text":5,"mode":493}],"origins":["https://github.com/acme/tool.git"]}],
[{"path":"work/tool","tracked":[{"path":"README.md","text":4,"mode":420},{"path":"bin/tool","text":3,"mode":493}],"origins":["https://github.com/acme/else.git"]}],
[{"path":"work/tool","tracked":[{"path":"README.md","text":4,"mode":420},{"path":"bin/tool","text":3,"mode":493}],"origins":["git@github.com:acme/tool.git"]}],
[{"path":"work/tool","tracked":[{"path":"README.md","text":4,"mode":420},{"path":"bin/tool","text":3,"mode":493}],"origins":["ssh://git@github.com/Acme/Tool"]}],
[{"path":"work/tool","tracked":[{"path":"README.md","text":4,"mode":420},{"path":"bin/tool","text":3,"mode":493}],"origins":["https://user@github.com/acme/tool"]}],
[{"path":"work/tool","tracked":[{"path":"README.md","text":4,"mode":420},{"path":"bin/tool","text":3,"mode":493}],"origins":["https://github.com:443/acme/tool"]}],
[{"path":"work/tool","tracked":[{"path":"README.md","text":4,"mode":420},{"path":"bin/tool","text":3,"mode":493}],"origins":["https://github.com/acme/tool?x=1"]}],
[{"path":"work/tool","tracked":[{"path":"README.md","text":4,"mode":420},{"path":"bin/tool","text":3,"mode":493}],"origins":["http://github.com/acme/tool"]}],
[{"path":"work/tool","tracked":[{"path":"README.md","text":4,"mode":420},{"path":"bin/tool","text":3,"mode":493}],"origins":["https://example.com/acme/tool"]}],
[{"path":"work/tool","tracked":[{"path":"README.md","text":4,"mode":420},{"path":"bin/tool","text":3,"mode":493}],"origins":[]}],
[{"path":"work/tool","tracked":[{"path":"README.md","text":4,"mode":420},{"path":"bin/tool","text":5,"mode":493}],"origins":["https://github.com/acme/tool.git","https://github.com/acme/tool-two.git"]}],
[{"path":"work/elsewhere","tracked":[{"path":"README.md","text":4,"mode":420}],"origins":["https://github.com/acme/tool.git"]}],
[{"path":"work/other/helper","tracked":[{"path":"README.md","text":4,"mode":420}],"origins":["https://github.com/other/helper.git"]}],
[{"path":"work/tool","tracked":[{"path":"README.md","text":4,"mode":420},{"path":"bin/tool","text":5,"mode":493}],"origins":["https://github.com/acme/tool.git"]},{"path":"work/foreign","tracked":[{"path":"bin/tool","text":3,"mode":493}],"origins":["https://github.com/else/where.git"]}],
[{"path":"work/bare","tracked":[{"path":"bin/tool","text":3,"mode":493}],"origins":[]},{"path":"work/tool","tracked":[{"path":"README.md","text":4,"mode":420},{"path":"bin/tool","text":5,"mode":493}],"origins":["https://github.com/acme/tool.git"]}]
]
}"""

pure value(row: Object, key: Str) -> Any { intent.field(row, key) }
pure obj(raw: Any) -> Object { raw.require(Object) ?? {} }
pure text(raw: Any) -> Str { raw.require(Str) ?? "" }
pure list(raw: Any) -> List[Any] { raw.require(List[Any]) ?? [] }
pure index(raw: Any) -> Int { raw.require(Int) ?? 0 }
pure expanded(input: Str, root: Path) -> Str { input.replace("<ROOT>", with: f"{root}") }
pure unpool(raw: List[Any]) -> List[Str] {
  var decoded: List[Str] = []
  for item in raw {
    let row = obj(item)
    if let Ok(literal) = value(row, "text").require(Str) { decoded += [literal]; continue }
    let base = decoded[index(value(row, "base"))]
    let prefix = index(value(row, "prefix"))
    let suffix = index(value(row, "suffix"))
    decoded += [base[..prefix] + text(value(row, "middle")) + base[base.byte_len() - suffix..]]
  }
  decoded
}
proc git(directory: Path, arguments: List[Str]) [process, error] -> Result[Unit, Error] {
  let ran = run.capture --text --timeout=30s git -C $directory @arguments
  fail f"fixture git failed: {ran.stderr}" unless ran.status.ok
  Ok(())
}
proc setup(root: Path, recipe: Object, document: Object, pool: List[Str]) [fs, process, env, error] -> Result[Unit, Error] {
  root.mkdir(parents: true)
  let dirs = list(list(value(document, "dirs"))[index(value(recipe, "dirs"))])
  for raw in dirs {
    let row = obj(raw)
    let directory = root / text(value(row, "path"))
    directory.mkdir(parents: true)
    directory.chmod(index(value(row, "mode")))
  }
  (root / "gitconfig").write("[user]\n\tname = T\n\temail = t@example.invalid\n")
  let repos = list(list(value(document, "repos"))[index(value(recipe, "repos"))])
  env ({HOME: f"{root / "home"}", GIT_CONFIG_GLOBAL: f"{root / "gitconfig"}", GIT_CONFIG_NOSYSTEM: "1", GIT_AUTHOR_DATE: "2026-01-01T00:00:00Z", GIT_COMMITTER_DATE: "2026-01-01T00:00:00Z", GIT_TERMINAL_PROMPT: "0"}) {
    for raw in repos {
      let repo = obj(raw)
      let directory = root / text(value(repo, "path"))
      git(directory, ["init", "--initial-branch=main"])?
      for item in list(value(repo, "tracked")) {
        let file = obj(item)
        let dest = directory / text(value(file, "path"))
        dest.parent().mkdir(parents: true)
        dest.write(expanded(pool[index(value(file, "text"))], root), mode: index(value(file, "mode")))
      }
      git(directory, ["add", "-A"])?
      git(directory, ["commit", "-m", "initial"])?
      for position, item in list(value(repo, "origins")) {
        let origin = text(item)
        if position == 0 { git(directory, ["remote", "add", "origin", origin])? } else { git(directory, ["remote", "set-url", "--add", "origin", origin])? }
      }
    }
  }?
  let files = list(list(value(document, "files"))[index(value(recipe, "files"))])
  for raw in files {
    let item = obj(raw)
    let dest = root / text(value(item, "path"))
    dest.parent().mkdir(parents: true)
    if let Ok(data) = value(item, "base64").require(Str) {
      dest.write(data.base64_decode()?, mode: index(value(item, "mode")))
    } else {
      dest.write(expanded(pool[index(value(item, "text"))], root), mode: index(value(item, "mode")))
    }
  }
  let links = list(list(value(document, "links"))[index(value(recipe, "links"))])
  for raw in links {
    let item = obj(raw)
    let dest = root / text(value(item, "path"))
    dest.parent().mkdir(parents: true)
    dest.symlink(to: fp"{expanded(text(value(item, "target")), root)}")?
  }
  # Symlink fingerprints include absolute target text, so restore them for this temp root.
  let manifest = root / "home/.local/state/sync/dl-owned.verified.json"
  if manifest.is_file() ?? false {
    let source = manifest.read_text()?
    if let Ok(decoded) = codec.decode("json", source) {
      let doc = obj(decoded)
      if let Ok(entries) = value(doc, "entries").require(Object) {
        var updated = entries
        var changed = false
        for entry in entries {
          let file = fp"{entry.key}"
          let record = obj(entry.value)
          if (file.is_symlink() ?? false) and value(record, "kind") == "F" and "fingerprint" in record {
            let target = file.readlink()?
            let digest = hash.sha256(bytes.from_text(f"L . 777 {target}\n")).hex()
            updated = updated.set(entry.key, record.set("fingerprint", digest))
            changed = true
          }
        }
        if changed { manifest.write(codec.encode("json", doc.set("entries", updated))?) }
      }
    }
  }
  Ok(())
}
pure loose_mask(input: Str) -> Str { rx"(cannot read [^\n]*?: ).*".replace(input, with: r"${1}<detail>") }
proc compare(golden: Object, name: Str, actual: Object) -> Result[Str?, Error] {
  let expected = obj(golden.get(name)?)
  let status = value(actual, "exit") == value(expected, "exit")
  let stdout = text(value(actual, "stdout"))
  let stderr = text(value(actual, "stderr"))
  let want_out = text(value(expected, "stdout"))
  let want_err = text(value(expected, "stderr"))
  let loose = value(expected, "loose") is true
  let out_ok = if loose { loose_mask(stdout) == loose_mask(want_out) } else { stdout == want_out }
  let err_ok = if loose { loose_mask(stderr) == loose_mask(want_err) or (stderr.starts_with("repomod:") and want_err.starts_with("repomod:")) } else { stderr == want_err }
  if status and out_ok and err_ok { return Ok(null) }
  Ok(f"{name}: expected exit {index(value(expected, "exit"))}, stdout {codec.encode("json", want_out)?}, stderr {codec.encode("json", want_err)?}; got exit {index(value(actual, "exit"))}, stdout {codec.encode("json", stdout)?}, stderr {codec.encode("json", stderr)?}")
}

test all_recorded_tools_cli_scenarios { |ctx|
  let document = obj(json.decode(recipes)?)
  let pool = unpool(list(value(document, "pool")))
  let golden_file = ctx.core_dir.parent() / "tests/repomod/tools-golden.json"
  let golden = obj(json.decode(golden_file.read_text()?)?)
  let entry = ctx.core_dir / "repomod/cli.xsh"
  var seen: Set[Str] = set.empty()
  var failures: List[Str] = []
  for number, raw in list(value(document, "cases")) {
    let recipe = obj(raw)
    let name = text(value(recipe, "name"))
    let root = ctx.temp_root / f"case-{number}/w"
    setup(root, recipe, document, pool)?
    let home = root / "home"
    let work = root / "work"
    let bin = home / ".local/bin"
    let extra = [text(item).replace("{root}", with: f"{root}").replace("{home}", with: f"{home}").replace("{bin}", with: f"{bin}") for item in list(value(recipe, "extra_path"))]
    let path_value = [@extra, "/usr/bin", "/bin", "/usr/sbin", "/sbin", f"{ctx.xsh_bin.parent()}"] .join(":")
    let vars: Map[Str, Str] = {HOME: f"{home}", PATH: path_value, REPOMOD_ROOT: f"{work}", REPOMOD_CATALOG: f"{root / "fleet/catalog.toml"}", GIT_CONFIG_GLOBAL: f"{root / "gitconfig"}", GIT_CONFIG_NOSYSTEM: "1", GIT_TERMINAL_PROMPT: "0", GIT_AUTHOR_DATE: "2026-01-01T00:00:00Z", GIT_COMMITTER_DATE: "2026-01-01T00:00:00Z", XDG_STATE_HOME: "", LANG: "C.UTF-8"}
    var overlay = vars
    for item in obj(value(recipe, "env")) { overlay = overlay.set(item.key, expanded(text(item.value), root)) }
    let base_args = [text(item) for item in list(value(recipe, "args"))]
    let names = if name + "-json" in golden { [name, name + "-json"] } else { [name] }
    for variant in names {
      let argv = if variant == name { base_args } else { base_args + ["--json"] }
      let ran = env (overlay) { run.capture --text --timeout=120s ${ctx.xsh_bin} $entry @argv }?
      let actual: Object = {exit: ran.status.exit_code()?, stdout: ran.stdout.replace(f"{root}", with: "<ROOT>"), stderr: ran.stderr.replace(f"{root}", with: "<ROOT>")}
      if let mismatch = compare(golden, variant, actual)? { failures += [mismatch] }
      seen = seen.add(variant)
    }
  }
  assert seen == set.from(golden.keys()), "fixture scenario names differ from golden corpus"
  fail failures.join("\n") unless failures.is_empty()
}
