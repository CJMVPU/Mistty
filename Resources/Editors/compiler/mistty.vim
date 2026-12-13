" Vim compiler file
" Language: Mistty config file
"

if exists("current_compiler")
  finish
endif
let current_compiler = "mistty"

CompilerSet makeprg=mistty\ +validate-config\ --config-file=%:S
CompilerSet errorformat=%f:%l:%m,%m
