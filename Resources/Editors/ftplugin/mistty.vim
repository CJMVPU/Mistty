" Vim filetype plugin file
" Language: Mistty config file
"

if exists('b:did_ftplugin')
  finish
endif
let b:did_ftplugin = 1

setlocal commentstring=#\ %s
setlocal iskeyword+=-

" Use syntax keywords for completion
setlocal omnifunc=syntaxcomplete#Complete

" Ask mistty to explain config keywords
setlocal keywordprg=mistty\ +explain-config

let b:undo_ftplugin = 'setl cms< isk< ofu< kp<'

if !exists('current_compiler')
  compiler mistty
  let b:undo_ftplugin .= " makeprg< errorformat<"
endif
