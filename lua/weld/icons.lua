-- Derived from mini.icons (MIT, Evgeni Chasnovski), with LazyVim's additions and LSP kinds.
local M = {}

local api = vim.api

-- colour -> "glyph:name,name ..."; names under Same share the icon of the filetype in place of the glyph
local FILES = {
  Azure = [[
:.vscodeignore 󰺾:CONTRIBUTING,CONTRIBUTING.md :devcontainer.json :tsconfig.build.json,tsconfig.json]],
  Blue = [[
:.go-version 󰒓:.xinitrc :.yarnrc.yml,yarn.lock 󰉻:CHANGELOG,CHANGELOG.md 󰎕:NEWS,NEWS.md]],
  Cyan = [[
󰊢:.mailmap :LICENSE,LICENSE.md,LICENSE.txt]],
  Green = [[
󰒓:.bash_profile,.bashrc,.nvmrc,.zshrc :.node-version,package.json 󰇁:FUNDING.yml :init.lua]],
  Grey = [[
󰒓:.containerignore,.ignore,.npmignore 󰊢:.keep]],
  Orange = [[
󰡨:.dockerignore 󰊢:.git 󰮠:.gitlab-ci.yml :.prettierignore]],
  Purple = [[
:.prettierrc 󰜻:CODEOWNERS 󱁤:PKGBUILD 󰝖:TODO,TODO.md]],
  Red = [[
󰒓:.DS_Store 󰊢:.gitkeep 󱃱:CODE_OF_CONDUCT,CODE_OF_CONDUCT.md]],
  Same = [[
perl:.gitolite.rc,example.gitolite.rc,gitolite.rc indent:.indent.pro,indent.pro
dosini:.oelint.cfg,.wakatime.cfg,pudb.cfg,setup.cfg cmakecache:CMakeCache.txt cmake:CMakeLists.txt
automake:GNUmakefile.am,Makefile.am,makefile.am conf:auto.master ant:build.xml m3quake:cm3.cfg lua:config.ld
requirements:constraints.txt,requirements.txt gosum:go.sum,go.work.sum ipfilter:ipf.rules gedcom:lltxxxxx.txt
lynx:lynx.cfg pfmain:main.cf.proto maxima:maxima-init.mac meson:meson_options.txt robots:robots.txt tcl:tclsh.rc]],
  Yellow = [[
󰱺:.eslintrc.js,eslint.config.js 󰒓:.fdignore,.rgignore :README,README.md,README.txt]],
}

local EXTENSIONS = {
  Azure = [[
󱎒:doc,docm,docx,dot,dotx 󰵸:gif 󰈣:mp3 󰈫:mp4 󰗄:zip]],
  Blue = [[
󰗄:7z 󰈟:webp 󰈣:wma 󰈫:wmv]],
  Cyan = [[
󰈣:aif 󰈫:mov 󰗄:tar]],
  Green = [[
󰈟:bmp 󰈫:mkv 󰗄:rar,xz 󰈣:wav 󱎏:xls,xlsm,xlsx,xlt,xltm,xltx]],
  Grey = [[
󰈫:avi,webm 󰗄:gz,tgz,z 󰈣:ogg]],
  Orange = [[
󰗄:bz,bz2,bz3 󰈣:flac 󰠮:ipynb 󰈥:jpeg,jpg 󰈫:m4v]],
  Purple = [[
:exs 󰫵:h 󰈣:m4a 󰈫:mpeg,mpg 󰸭:png 󰗄:txz]],
  Red = [[
󰈫:cast :eps 󰖳:exe 󱎐:pps,ppsm,ppsx,ppt,pptm,pptx 󰗄:rpm,sit 󰈣:snd]],
  Same = [[
json:code-snippets conf:conf purescript:purs terraform:tf]],
  Yellow = [[
󰈫:3gp 󰈣:aac 󰈟:tif,tiff 󰗄:zst]],
}

local FILETYPES = {
  Azure = [[
󰝚:abc 󰫮:abel,asy,atlas 󱁷:ada :arduino 󰫯:beancount,brighterscript
󰒓:confini,fvwm,gtkrc,ipfilter,lilo,mplayerconf,mrxvtrc,muttrc,wvdial,xf86conf 󱍓:coq 󰙲:cpp 󰔠:crontab 󰫰:csp 󰌜:css
:csv_pipe 󰫱:dcl,dsl 󰯂:dosini 󱁉:dot 󰫲:earthfile,esterel,execline :elm 󰫳:factor,fan,fluent 󱡠:fzf 󰪁:gemtext 󰊢:gitrebase
󰟓:go,gomod 󰫴:gprof :groovy 󰲒:haskellpersistent 󰫵:hcl 󰌝:htmlos 󱗿:idlang 󰫶:info,initng 󰫷:j,jsp :javascriptreact 󰫹:lss
󰢱:lua 󰫺:m17ndb,mel,mgp,mp,murphi :ministarter 󰘨:mma 󰍡:msmessages 󱗞:mustache 󱄅:nix 󰫻:nsis,numbat :papp,perl,tt2 󰗊:po
󰫽:poefilter,pq,psl 󰨊:ps1xml 󰌠:pymanifest 󰝖:qf 󰫾:qml 󰐗:quarto 󰫿:rescript 󰟔:rhelp 󰍔:rmarkdown,rmd 󰚞:rtf 󰱐:sas
󰬀:sather,skhd,slint 󰪶:scdoc :solidity 󰆼:sqlanywhere 󰍛:srec 󱩼:tads 󰬁:tap,taskedit,templ,tera,tla :tcsh
󰭎:telescopeprompt 󱁢:terraform-vars :texinfo 󰛦:typescript 󰬛:typst 󰻇:usd 󱂌:vdmsl 󰬄:wsml 󰬅:xbl 󰗀:xquery 󰬇:ziggy_schema]],
  Blue = [[
󱁤:apkbuild 󰣇:arch 󰫮:asn :aspperl,plp 󰒓:asterisk,cfg,dictdconf,grub,pf,povini,qmldir,quake,wget2,xdefaults 󰋄:bass
󰠡:blueprint 󰙱:c 󰲒:cabal 󰫰:cabalproject,cangjie,capnp,chill,chuck,clean,csc
󰷐:changelog,debchangelog,logcheck,neomuttlog,pacmanlog,purifylog,rcslog,upstreaminstalllog,upstreamlog,usserverlog,usw2kagtlog
󰓙:checkhealth 󱌼:cobol 󰈮:codeowners 󰆘:cook :dart 󰫱:dax 󰡨:dockerfile 󰋘:doxygen 󰫲:elmfilt 󰫳:fdcc,foam :fsharp
󰫴:gdmo,gvpr 󰊢:gitsendemail 󰠳:helm 󰫶:inittab 󰏗:iss 󰘦:jq 󰫸:kivy 󱈙:kotlin 󰒲:lazy 󱪹:ledger 󰖬:mediawiki 󰫺:meson 󰍡:messages
󰆾:move 󰫻:natural,netlinx 󰙅:netrw :norg 󰫼:obse,opam 󱥸:octave 󰮔:odin 󰜎:overseerform,overseerlist 󰫽:pkl,plm,pyret
:prisma 󰇮:procmail 󰨊:ps1 󰟔:r 󰁯:rbs 󰫿:rebol 󰆨:sendpr 󰬀:sindaout,snnsres,structurizr 󱃜:sm 󰘐:solution :spec
󰆼:sqlinformix 󰔏:takout 󰬁:tal,trasys 󱁢:terraform 󰌝:tidy :tsv :typescriptreact 󰬂:udevrules :v 󰨛:vhs :viminfo 󰬃:vrml
󰦓:wdiff 󰬄:wgsl 󰯂:winbatch 󰬅:xxd 󰬇:ziggy]],
  Cyan = [[
󰒓:a2ps,cfengine,config,eterm,fvwm2m4,ldapconf,limits,mailcap,named,pamconf,rc,sensors,virata
󰫮:aflex,amiga,antlr,autoit,ayacc 󰫯:bc,bindzone,bst :bicep 󰫰:ch,chatito,cl,cmod,cpon,csdl,cterm,cweb
󰫱:dcd,deb822sources,dep3patch,desc,dtd 󰫲:edif,eviews 󰆼:esdl 󰫳:fgl,form,framescript,func 󰫴:gel,glsl,gp,gretl,group
󰟓:gosum 󰫵:hamster,hastepreproc,hoon 󱡀:harpoon :hyprlang 󰫶:ist 󰫷:jal,jam,jargon
󰫹:lace,lifelines,lite,lnkmap,lout,lscript :llvm 󰫺:mermaid,mf,mgl,mib,modsim3,monk,mupad :minipick 󰫻:nroff
󰫼:objdump,ondir :org 󰫾:qb64 󰫿:raml,rapid,rng,rpcgen,rpl 󱘗:ron
󰬀:salt,shaderslang,sisu,slpreg,slrnsc,snobol4,soy,specman,sway,sysml 󰬁:tar,tli,trace32 󰢱:teal :tiasm 󰬂:upstart
󰬃:vdf,vera,voscm,vsejcl 󰬄:webmacro :wit 󰬅:xmodmap 󰬆:yang]],
  Green = [[
󰫮:abap,abaqus,aspvbs 󰒓:apache,gitolite,gnash,logindefs,neomuttrc,ratpoison,resolv,samba,sshconfig,tmux,xinetd
󰪶:autodoc :bash,elvish,zsh 󰫯:btm :bzl 󰐅:cedar,query 󰲒:chaskell 󰫰:chordpro,crm :clojure
:context,initex,plaintex,tex 󰌛:cs :csv :cuda 󰜘:cvs :d 󰫱:datascript :django 󰯂:dosbatch :dune 󰫲:elf 󰘧:elsa
󰫳:firrtl,flix,foxpro :gdresource 󰊢:gitcommit 󰌞:handlebars 󰫵:hb,hurl 󰘦:hjson 󰌝:htmldjango 󰫶:icon 󰉶:indent 󱗆:inko
󰬷:jproperties 󰫸:kerml,koka 󱘗:lalrpop :liquid 󰂾:livebook 󰢱:luau 󰫺:m3quake,mlir,model :minifiles,minifiles-help
󰰓:nginx 󱁉:ntriples 󰙅:nvimtree :opencl 󰫽:progress,ptx 󰫿:rexx,rib,rnc,rpgle,rrst 󰟔:rnoweb 󰬀:sdc,sile,snnspat,swig
󰖟:services,snnsnet,wml 󱔎:snakemake 󰙱:splint 󰍛:systemverilog,verilog,verilogams,vhdl 󰓻:tags 󰔏:takcmp 󰬁:template
󰅭:teraterm 󰔱:treetop 󱣖:tsscl 󰳗:turtle :twig 󰬂:upstreamdat 󱂌:vdmrt :vim 󰡄:vue 󰍹:xpm2 󰗀:xslt 󰬇:zimbu 󰗄:zip]],
  Grey = [[
󰆼:acedb,esqlc,msql,ql,shada,sql,sqlj
󰒓:apachestyle,asteriskvm,cabalconfig,conf,denyhosts,fetchmail,gpg,libao,map,readline,slpconf,sudoers,updatedb 󰫮:ave
:awk,csh,fish,sh,terminfo 󰭟:bat,dracula 󰕲:catalog 󰫰:cheetah,conaryrecipe :crystal
󰫱:def,dnsmasq,docbksgml,docbkxml,dylanintr 󰛺:edgy :editorconfig 󰫲:expect 󰋊:fstab 󰈺:gdb,pike 󰫴:gn 󰟓:gotmpl 󰅴:haml
󰪶:haredoc 󰫵:haxe,httest,hy 󰜘:hgcommit 󰫶:idris2,ipkg 󰫷:jgraph,jovial 󰚩:karel,krl,robots 󰫸:kdl,kscript 󰄛:kitty :lisp
󰴈:lotos 󰫹:lpc 󰍔:lsp_markdown,markdown 󰫺:m3build,mallard,maxima,mmp,mss 󱁤:make 󱌢:mason 󰽥:moonscript 󰝴:ninja 󱁉:nq 󰆧:obj
󱦗:occam 󰟵:passwd 󱖿:pony 󰫽:ppwiz :purescript 󰌠:python2 󰫾:quickbms 󰫿:radiance,reva 󱂇:routeros 󰘧:scheme
󰬀:sd,sgmllnx,skill,smithy,sqr 󰧻:slice :smali,z8a :squirrel 󰴒:stylus 󰆦:supercollider :systemd 󰬁:tablegen 󱣖:tssop
󰬂:uc,uil 󰍛:valgrind 󰬄:wdl 󰯊:web 󱂚:yaml.ansible 󰬇:zserio]],
  Orange = [[
󰫮:aap,ampl 󰀫:alpha
󰒓:aptconf,dictconf,elinks,gitconfig,hostsaccess,i3config,modconf,msmtp,pfmain,slrnrc,sysctl,udevconf :asmh8300
:astro 󰫯:baan 󰃫:bitbake 󰫰:cairo,cdl,ctrlh,cupl,cypher 󰶞:chaiscript 󱁤:cmake 󰕮:dashboard 󰣚:debcontrol 󰏪:dhall
󰫱:dns,dylanlid 󰴭:eruby 󱗆:falcon 󰫳:freebasic,fsh
󰊢:git,neogitcommitselectview,neogitcommitview,neogitconsole,neogitdiffview,neogitgitcommandhistory,neogitlogview,neogitpopup,neogitrebasetodo,neogitreflogview,neogitrefsview,neogitstatus
󰟓:godoc 󰲸:hlsplaylist 󰫵:hog 󰌝:html,xhtml 󰌷:http 󰫶:ibasic,inform 󰫷:janet 󰬷:java 󰘦:json5 󰖷:just 󰫸:kwt 󱎦:larch,lilypond
󰅶:latte 󰫹:lex,logtalk,lyrics 󰘧:lprolog,sml 󰇮:mailaliases 󰫺:master,modula2 󰿈:matlab :minideps-confirm
󰆼:mysql,plsql,sqlforms,sqloracle 󰀵:objc,objcpp :ocaml 󰫼:openroad 󰌟:phtml 󰫽:privoxy 󰖟:protocols :puppet 󰫿:rasi,redif
:rfc_csv 󱘗:rust :sbt 󰈲:sieve 󰛥:sil,swift 󰬀:smil,spice,spup 󰨖:ssa 󰄚:st :svelte 󰜘:svn 󰄛:tiger :toml :tt2html
󰬂:udevperm :vroom 󰌌:xcompose 󰗀:xml 󰬆:yacc :zig,zir 󰬇:zimbutempl]],
  Purple = [[
󱘎:aerial,requirements 󰒓:alsaconf,exim,hostconf,icemenu,kconfig,loginaccess,manconf,sshdconfig,swayconfig,texmf
󰫮:aml,art :asm,avra,fasm,ia64,masm,nasm,pic,tasm,vmasm 󱁤:automake 󰫯:basic,blank,brightscript,bsdl :bicep-params 󰙱:c3
󰫰:clipper,cucumber,cuplsim :csv_whitespace 󰙲:cynlib 󰍹:desktop 󰫲:ecd :elixir 󰈇:exports 󰖬:flexwiki 󰫳:focexec 󱈚:fortran
:gdshader 󰊢:gitignore 󰦥:gleam 󰺒:gnuplot 󰫴:goaccess,grads,gyp 󰟓:gowork 󰫵:hack 󰲒:haskell 󰋖:help 󰫷:jess :julia 󰫸:kos
󰫹:ld,ldif,lf,lidris2,lnk 󱎦:lean 󰌜:less :lhaskell 󰐹:liquidsoap 󰫺:mbsyncrc,msidl,mush :nu 󰙅:oil 󰫼:omnimark,opl
󰖂:openvpn 󰌟:php :pod 󰫽:poke,pov,psf :ppd :pug 󰫿:rego 󰢌:remind 󱗆:roc 󰘨:sage 󰬀:sicad,simula,slpspi,strace 󰘦:spajson
󰆼:sqlhana 󰌝:superhtml 󱒋:taskdata 󰬁:thrift,trustees,tsalt,typespec 󰐨:tpp 󱆀:tutor 󰌷:urlshortcut 󰬝:vala 󰛤:vb 󱂌:vento
󰬃:vgrindefs :wat 󰯂:wsh 󰌌:xkb :yaml]],
  Red = [[
:a65,asm68k 󰫮:ahdl,ant 󰣚:autopkgtest,debcopyright 󰛖:bdf 󰫐:blade 󰜘:bzr 󰃵:calendar 󰻫:cdc
󰒓:cdrdaoconf,cgdbrc,cmusrc,gkrellmrc,lynx,netrc,pilrc,pinfo,setserial,uci,zathurarc 󰠶:cdrtoc 󰫰:cf,chicken,coco
󱁤:cmakecache,fpcmake :csv_semicolon,rfc_semicolon
󰃤:dapui_breakpoints,dapui_console,dapui_hover,dapui_scopes,dapui_stacks,dapui_watches 󰦓:diff
󰫱:dircolors,diva,dtml,dtrace,dts,dylan :erlang 󰫲:euphoria3 󰬽:forth 󰫴:gedcom 󰹄:gift 󰡷:graphql 󰫵:hare,hercules :heex
󰚲:htmlangular 󰌝:htmlm4 󰫶:idl 󰬷:javacc 󰌞:javascript.glimmer :jinja 󰫸:kix 󰫹:lc 󰇮:mail,pine 󰲓:maple 󰫺:mix,mmix,modula3
󰈸:mojo 󰫻:nastran,nickel 󰱑:neotest-output-panel,neotest-summary 󱤊:pascal 󰈚:pbtxt 󰐪:pcap,ptcap 󰫽:pccts,pcmk,pli,promela
󰈦:pdf 󰆼:proc :proto 󰘧:racket 󰪶:registry 󰴭:ruby 󰟬:sass,scss :scala 󰬀:sdl,sgml,smith,sparql,spyce,surface 󰟥:sed
󱒒:sindacmp 󰟽:sl 󰄨:smcl :starlark 󰝫:stata 󰔏:tak 󰛓:tcl 󰬁:tf 󰜥:tilde 󰙅:trouble 󰛦:typescript.glimmer :xs]],
  Yellow = [[
󰭁:8th 󰫮:abnf,aidl,antlr4,authzed,autohotkey 󰀵:applescript 󰪶:asciidoc 󰫯:b,bp 󱉟:bib 󰾡:bpftrace 󰹳:change 󰞸:corn 󰫰:cqlang
󰝚:cue 󰒓:cvsrc,esmtprc,lftp,litestep,nanorc,ora,pamenv,screen,squid,wget 󰙲:cynpp 󰫱:dafny,debsources,djot,docbk
󰙅:dirpager,neo-tree,neo-tree-popup :dotenv :eelixir 󱕫:eiffel :epuppet 󰫲:euphoria4 󰫳:faust,fusion :fennel
:gdscript 󰊢:gitattributes 󰫴:groff,gsp 󰫵:haste,hylo 󰋘:hex 󰓎:hollywood 󰌝:htmlcheetah 󰫶:ishd 󰌞:javascript
󱨎:jjdescription 󰘦:json,jsonc,jsonl 󰫷:jsonnet 󰫹:leex,lsl 󰪂:leo 󰫺:m4,moo 󰗚:man,manual :mininotify,mininotify-history
󰫻:n1ql,ncf :nim 󱊈:nqc :openscad 󰍔:pandoc 󰌇:pem :postscr 󰜆:prescribe :prolog 󱘻:prql 󰫽:pyrex 󰌠:python 󰫿:racc,rcs
󱖉:raku 󰚩:robot 󰊄:rst 󰂓:scilab :sexplib 󰬀:sgmldecl,sinda,slang,stp :smarty 󰨖:srt 󰜡:svg 󰛥:swiftgyb 󰦪:text 󰬁:tiltfile
󱁉:trig 󱣖:tssgm :tt2js 󱘎:ungrammar 󰡉:unison 󰬂:upstreamrpt 󱂌:vdmpp 󰬅:xmath 󰍹:xpm 󰗀:xsd 󰡨:yaml.docker-compose 󰬆:yuck]],
}

local LSP_KINDS = {
  Array = { "", "WeldIconCyan" },
  Boolean = { "󰨙", "WeldIconYellow" },
  Class = { "", "WeldIconYellow" },
  Color = { "", "WeldIconMagenta" },
  Constant = { "󰏿", "WeldIconYellow" },
  Constructor = { "", "WeldIconYellow" },
  Enum = { "", "WeldIconYellow" },
  EnumMember = { "", "WeldIconCyan" },
  Event = { "", "WeldIconYellow" },
  Field = { "", "WeldIconAzure" },
  File = { "", "WeldIconMuted" },
  Folder = { "", "WeldIconBlue" },
  Function = { "󰊕", "WeldIconBlue" },
  Interface = { "", "WeldIconCyan" },
  Key = { "", "WeldIconMagenta" },
  Keyword = { "", "WeldIconMagenta" },
  Method = { "󰊕", "WeldIconBlue" },
  Module = { "", "WeldIconMagenta" },
  Namespace = { "󰦮", "WeldIconMagenta" },
  Null = { "", "WeldIconMuted" },
  Number = { "󰎠", "WeldIconYellow" },
  Object = { "", "WeldIconCyan" },
  Operator = { "", "WeldIconCyan" },
  Package = { "", "WeldIconYellow" },
  Property = { "", "WeldIconAzure" },
  Reference = { "", "WeldIconCyan" },
  Snippet = { "󱄽", "WeldIconGreen" },
  String = { "", "WeldIconGreen" },
  Struct = { "󰆼", "WeldIconYellow" },
  Text = { "", "WeldIconMuted" },
  TypeParameter = { "", "WeldIconMagenta" },
  Unit = { "", "WeldIconYellow" },
  Value = { "", "WeldIconYellow" },
  Variable = { "󰀫", "WeldIconAccent" },
}

local DEFAULT = { "\u{f0214}", "WeldIconGrey" }
local files, extensions, filetypes ---@type table<string, string[]>, table<string, string[]>, table<string, string[]>
local matched = {} ---@type table<string, string[]|false> names only filetype detection knows

local function parse(source)
  local icons = {}
  for color, text in pairs(source) do
    for glyph, names in text:gmatch("([^%s:]+):(%S+)") do
      local icon = color == "Same" and filetypes[glyph] or { glyph, "WeldIcon" .. color }
      for name in names:gmatch("[^,]+") do
        icons[name] = icon
      end
    end
  end
  return icons
end

local function detect(filename)
  local ok, ft = pcall(vim.filetype.match, { filename = filename, contents = { "" } })
  return ok and ft and filetypes[ft]
end

function M.refresh_highlights()
  local palette = require("weld.theme").palette() or {}
  for name, link in pairs({
    Azure = "Function",
    Blue = "DiagnosticInfo",
    Cyan = "DiagnosticHint",
    Green = "DiagnosticOk",
    Grey = "Normal",
    Orange = "DiagnosticWarn",
    Purple = "Constant",
    Red = "DiagnosticError",
    Yellow = "DiagnosticWarn",
  }) do
    api.nvim_set_hl(0, "WeldIcon" .. name, { link = link })
  end
  for name, color in pairs({ Accent = "accent", Magenta = "color5", BrightCyan = "color14", Muted = "color8" }) do
    api.nvim_set_hl(0, "WeldIcon" .. name, palette[color] and { fg = palette[color] } or { link = "Normal" })
  end
end

function M.dir(expanded)
  return expanded and "" or "", "WeldIconBlue"
end

---@param path? string
---@param ft? string filetype to use when the name says nothing
---@return string glyph, string hl_group, boolean is_default
function M.file(path, ft)
  if not filetypes then
    filetypes = parse(FILETYPES)
    files, extensions = parse(FILES), parse(EXTENSIONS)
  end
  local name = path and vim.fs.basename(path) or ""
  local icon = files[name]
  -- the longest known extension: "tar.gz" before "gz"
  local first = name:find("%..", 2)
  local dot = first
  while dot and not icon do
    icon = extensions[name:sub(dot + 1):lower()]
    dot = name:find("%..", dot + 1)
  end
  if not icon and name ~= "" then
    if matched[path] == nil then
      matched[path] = first and detect("aaa" .. name:sub(first):lower()) or detect(path) or false
    end
    icon = matched[path]
  end
  icon = icon or (ft and filetypes[ft]) or DEFAULT
  return icon[1], icon[2], icon == DEFAULT
end

function M.lsp_kind(kind)
  local icon = LSP_KINDS[kind] or { "\u{f078b}", "WeldIconRed" }
  return icon[1], icon[2]
end

function M.setup()
  M.refresh_highlights()
  api.nvim_create_autocmd("ColorScheme", {
    group = api.nvim_create_augroup("WeldIcons", { clear = true }),
    callback = M.refresh_highlights,
  })
end

return M
