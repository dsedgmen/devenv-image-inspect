" autoload/image_inspect.vim — Vim frontend for devenv-image-inspect CLI
if exists('g:autoloaded_image_inspect')
  finish
endif
let g:autoloaded_image_inspect = 1

let s:browser_bufnr = -1

function! s:cli() abort
  if exists('g:image_inspect_cli') && !empty(g:image_inspect_cli)
    return g:image_inspect_cli
  endif
  let l:candidates = []
  if exists('$DEVENV_IMAGE_INSPECT_DIR') && !empty($DEVENV_IMAGE_INSPECT_DIR)
    call add(l:candidates, $DEVENV_IMAGE_INSPECT_DIR . '/bin/devenv-image-inspect')
  endif
  call add(l:candidates, expand('<sfile>:p:h:h') . '/bin/devenv-image-inspect')
  call add(l:candidates, expand('~/.local/bin/devenv-image-inspect'))
  call add(l:candidates, '/usr/bin/devenv-image-inspect')
  for l:c in l:candidates
    if executable(l:c)
      return l:c
    endif
  endfor
  if executable('devenv-image-inspect')
    return 'devenv-image-inspect'
  endif
  return ''
endfunction

function! s:shellesc(s) abort
  return shellescape(a:s, 1)
endfunction

function! image_inspect#resolve_ref(...) abort
  if a:0 >= 1 && !empty(a:1)
    return a:1
  endif
  let l:cword = expand('<cWORD>')
  if l:cword =~# '^[A-Za-z0-9._/-]\+:[A-Za-z0-9._-]\+$' || l:cword =~# '^[A-Za-z0-9._/-]\+$'
    if l:cword !~# '^[./]'
      return l:cword
    endif
  endif
  return input('Image ref: ')
endfunction

function! s:run(args) abort
  let l:cli = s:cli()
  if empty(l:cli)
    echohl ErrorMsg | echomsg 'image-inspect: devenv-image-inspect CLI not found' | echohl None
    return []
  endif
  let l:out = systemlist(s:shellesc(l:cli) . ' ' . a:args)
  if v:shell_error
    echohl ErrorMsg | echomsg 'image-inspect: ' . join(l:out, ' ') | echohl None
    return []
  endif
  return l:out
endfunction

function! s:json_decode(lines) abort
  if empty(a:lines)
    return {}
  endif
  try
    return json_decode(join(a:lines, "\n"))
  catch
    echohl ErrorMsg | echomsg 'image-inspect: failed to parse CLI JSON' | echohl None
    return {}
  endtry
endfunction

function! s:compose_ref(repo, choice) abort
  if empty(a:choice)
    return ''
  endif
  if a:choice[0] ==# '@'
    return a:repo . a:choice
  endif
  if a:choice =~# '^sha256:'
    return a:repo . '@' . a:choice
  endif
  return a:repo . ':' . a:choice
endfunction

function! s:pick_tag(repo, local_tags, local_digests, remote_tags) abort
  let l:labels = []
  let l:values = []
  let l:seen = {}
  for l:t in a:local_tags
    call add(l:labels, l:t . ' (local tag)')
    call add(l:values, l:t)
    let l:seen[l:t] = 1
  endfor
  for l:d in a:local_digests
    let l:key = '@' . l:d
    if !has_key(l:seen, l:key)
      let l:short = substitute(l:d, '^sha256:', '', '')
      let l:short = l:short[0:11]
      call add(l:labels, '@' . l:short . '… (local digest)')
      call add(l:values, l:key)
      let l:seen[l:key] = 1
    endif
  endfor
  for l:t in a:remote_tags
    if !has_key(l:seen, l:t)
      call add(l:labels, l:t)
      call add(l:values, l:t)
      let l:seen[l:t] = 1
    endif
  endfor
  if empty(l:values)
    echohl ErrorMsg | echomsg 'image-inspect: no tags/digests for ' . a:repo | echohl None
    return ''
  endif
  if len(l:values) == 1
    return l:values[0]
  endif
  if len(l:values) <= 30
    let l:choices = ['Select tag/digest for ' . a:repo . ':']
    let l:i = 0
    while l:i < len(l:labels)
      call add(l:choices, printf('%d. %s', l:i + 1, l:labels[l:i]))
      let l:i += 1
    endwhile
    let l:n = inputlist(l:choices)
    if l:n < 1 || l:n > len(l:values)
      return ''
    endif
    return l:values[l:n - 1]
  endif
  let l:default = get(a:local_tags, 0, '')
  if empty(l:default) && !empty(a:local_digests)
    let l:default = '@' . a:local_digests[0]
  endif
  if empty(l:default)
    let l:default = 'latest'
  endif
  return input('Tag or @digest for ' . a:repo . ': ', l:default)
endfunction

" Resolve ref, pick tag/digest if needed, confirm remote pull. Returns local ref or ''.
function! image_inspect#ensure_ref(...) abort
  let l:ref = image_inspect#resolve_ref(get(a:000, 0, ''))
  if empty(l:ref)
    return ''
  endif
  let l:st = s:json_decode(s:run('--no-remote-tags status ' . s:shellesc(l:ref)))
  if empty(l:st)
    return ''
  endif
  if !get(l:st, 'Explicit', 0)
    let l:local_tags = get(l:st, 'LocalTags', [])
    let l:local_digests = get(l:st, 'LocalDigests', [])
    let l:remote_tags = []
    if empty(l:local_tags) && empty(l:local_digests)
      echomsg 'image-inspect: checking remote tags for ' . l:st.Repository . '…'
      let l:taginfo = s:json_decode(s:run('tags --json ' . s:shellesc(l:st.Repository)))
      if empty(l:taginfo)
        return ''
      endif
      let l:local_tags = get(l:taginfo, 'LocalTags', l:local_tags)
      let l:local_digests = get(l:taginfo, 'LocalDigests', l:local_digests)
      let l:remote_tags = get(l:taginfo, 'RemoteTags', [])
    else
      echomsg 'image-inspect: selecting local tag/digest for ' . l:st.Repository . '…'
    endif
    let l:choice = s:pick_tag(l:st.Repository, l:local_tags, l:local_digests, l:remote_tags)
    if empty(l:choice)
      return ''
    endif
    let l:ref = s:compose_ref(l:st.Repository, l:choice)
    let l:st = s:json_decode(s:run('--no-remote-tags status ' . s:shellesc(l:ref)))
    if empty(l:st)
      return ''
    endif
  endif
  if get(l:st, 'Local', 0)
    return l:st.Ref
  endif
  let l:ans = confirm("Image not found locally:\n" . l:ref . "\n\nPull from registry?", "&Yes\n&No", 2)
  if l:ans != 1
    return ''
  endif
  echomsg 'image-inspect: pulling ' . l:ref . '…'
  let l:out = s:run('pull ' . s:shellesc(l:ref))
  if empty(l:out)
    return ''
  endif
  return l:out[-1]
endfunction

function! s:sanitize_lines(lines) abort
  let l:out = []
  for l:line in a:lines
    let l:line = substitute(l:line, "\r\n", "\n", 'g')
    let l:line = substitute(l:line, "\r", "\n", 'g')
    if stridx(l:line, "\n") >= 0
      call extend(l:out, split(l:line, "\n", 1))
    else
      call add(l:out, l:line)
    endif
  endfor
  return l:out
endfunction

function! s:is_binary_content(lines) abort
  let l:n = min([len(a:lines), 80])
  let l:i = 0
  let l:nonprint = 0
  let l:total = 0
  while l:i < l:n
    let l:line = a:lines[l:i]
    if stridx(l:line, "\n") >= 0
      " already split elsewhere; still scan bytes
    endif
    let l:j = 0
    while l:j < strlen(l:line)
      let l:b = char2nr(l:line[l:j])
      let l:total += 1
      if l:b < 32 || l:b == 127
        let l:nonprint += 1
      endif
      let l:j += 1
    endwhile
    let l:i += 1
  endwhile
  return l:total > 0 && (l:nonprint * 1.0 / l:total) > 0.10
endfunction

function! s:file_body_lines(content) abort
  if s:is_binary_content(a:content)
    return ['(binary file — contents not shown)', '(' . len(a:content) . ' line chunks from CLI)']
  endif
  return a:content
endfunction

function! s:open_buf(name, lines, filetype) abort
  execute 'silent! botright new' fnameescape(a:name)
  setlocal buftype=nofile bufhidden=wipe noswapfile nobuflisted nowrap
  if !empty(a:filetype)
    execute 'setlocal filetype=' . a:filetype
  endif
  setlocal modifiable
  call setline(1, s:sanitize_lines(a:lines))
  setlocal nomodifiable
  nnoremap <buffer> <silent> q :close<CR>
endfunction

function! s:basename(path) abort
  let l:p = substitute(a:path, '/$', '', '')
  if empty(l:p) || l:p ==# '/' | return '/' | endif
  return fnamemodify(l:p, ':t')
endfunction

function! s:parent_path(path) abort
  if empty(a:path) || a:path ==# '/' | return '/' | endif
  let l:parent = fnamemodify(substitute(a:path, '/$', '', ''), ':h')
  return empty(l:parent) ? '/' : l:parent
endfunction

function! s:parse_fs_line(line) abort
  let l:parts = split(a:line, "\t", 1)
  if len(l:parts) < 2 | return ['', ''] | endif
  return [l:parts[0], l:parts[1]]
endfunction

function! s:human_size(n) abort
  let l:n = str2nr(a:n)
  let l:units = ['B', 'K', 'M', 'G', 'T']
  let l:i = 0
  while l:n >= 1024 && l:i < len(l:units) - 1
    let l:n = l:n / 1024.0
    let l:i += 1
  endwhile
  if l:i == 0
    return printf('%d%s', float2nr(l:n), l:units[l:i])
  endif
  return printf('%.1f%s', l:n, l:units[l:i])
endfunction

function! s:ensure_browser() abort
  if s:browser_bufnr > 0 && bufexists(s:browser_bufnr)
    let l:wins = win_findbuf(s:browser_bufnr)
    if !empty(l:wins)
      call win_gotoid(l:wins[0])
    else
      execute 'buffer' s:browser_bufnr
    endif
    return s:browser_bufnr
  endif
  silent! botright new
  setlocal buftype=nofile bufhidden=hide noswapfile nobuflisted nowrap
  setlocal filetype=imageinspectfs
  let s:browser_bufnr = bufnr('%')
  let b:image_inspect_kind = 'fs'
  nnoremap <buffer> <silent> q :close<CR>
  nnoremap <buffer> <silent> <CR> :call image_inspect#browser_enter()<CR>
  nnoremap <buffer> <silent> l :call image_inspect#browser_enter()<CR>
  nnoremap <buffer> <silent> o :call image_inspect#browser_enter()<CR>
  nnoremap <buffer> <silent> - :call image_inspect#browser_back()<CR>
  nnoremap <buffer> <silent> <BS> :call image_inspect#browser_back()<CR>
  nnoremap <buffer> <silent> h :call image_inspect#browser_back()<CR>
  nnoremap <buffer> <silent> u :call image_inspect#browser_back()<CR>
  nnoremap <buffer> <silent> s :call image_inspect#browser_search()<CR>
  nnoremap <buffer> <silent> / :call image_inspect#browser_search()<CR>
  nnoremap <buffer> <silent> g :call image_inspect#browser_goto()<CR>
  nnoremap <buffer> <silent> R :call image_inspect#browser_refresh()<CR>
  nnoremap <buffer> <silent> L :call image_inspect#layers(get(b:, 'image_inspect_ref', ''))<CR>
  nnoremap <buffer> <silent> F :call image_inspect#fs(get(b:, 'image_inspect_ref', ''), '/')<CR>
  return s:browser_bufnr
endfunction

function! s:set_browser_lines(lines, ref, path, mode, return_path, query, layer) abort
  call s:ensure_browser()
  setlocal modifiable
  call deletebufline('%', 1, '$')
  call setline(1, s:sanitize_lines(a:lines))
  setlocal nomodifiable
  let b:image_inspect_ref = a:ref
  let b:image_inspect_path = a:path
  let b:image_inspect_mode = a:mode
  let b:image_inspect_return_path = a:return_path
  let b:image_inspect_query = a:query
  let b:image_inspect_layer = a:layer
endfunction

function! s:listing_view(listing, path) abort
  let l:shown = []
  let l:targets = []
  if a:path !=# '/'
    call add(l:shown, 'd  ../')
    call add(l:targets, {'typ': 'd', 'path': '..'})
  endif
  for l:line in a:listing
    let [l:typ, l:full] = s:parse_fs_line(l:line)
    if empty(l:typ) || empty(l:full) | continue | endif
    if l:full ==# a:path || l:full ==# a:path . '/' || (a:path ==# '/' && l:full ==# '/')
      continue
    endif
    let l:name = s:basename(l:full)
    if l:typ ==# 'd' || (l:typ !=# 'l' && l:full =~# '/$')
      if l:name !=# '/' && l:name !~# '/$' | let l:name .= '/' | endif
      call add(l:shown, 'd  ' . l:name)
    elseif l:typ ==# 'l'
      " Symlink→dir is emitted with a trailing '/' by the CLI.
      if l:full =~# '/$' && l:name !~# '/$' | let l:name .= '/' | endif
      call add(l:shown, 'l  ' . l:name)
    else
      call add(l:shown, 'f  ' . l:name)
    endif
    call add(l:targets, {'typ': l:typ, 'path': l:full})
  endfor
  return [l:shown, l:targets]
endfunction

function! s:search_view(hits) abort
  let l:shown = []
  let l:targets = []
  for l:line in a:hits
    let [l:typ, l:full] = s:parse_fs_line(l:line)
    if empty(l:typ) || empty(l:full) | continue | endif
    call add(l:shown, l:typ . '  ' . l:full)
    call add(l:targets, {'typ': l:typ, 'path': l:full})
  endfor
  return [l:shown, l:targets]
endfunction

function! s:current_target() abort
  if !exists('b:image_inspect_targets') || !exists('b:image_inspect_body_start')
    return {}
  endif
  let l:idx = line('.') - b:image_inspect_body_start
  if l:idx < 0 || l:idx >= len(b:image_inspect_targets)
    return {}
  endif
  return b:image_inspect_targets[l:idx]
endfunction

function! s:render_dir(ref, path, focus) abort
  let l:path = empty(a:path) ? '/' : a:path
  let l:listing = s:run('fs ' . s:shellesc(a:ref) . ' ' . s:shellesc(l:path) . ' 1')
  if empty(l:listing) | return | endif
  let [l:shown, l:targets] = s:listing_view(l:listing, l:path)
  let l:hdr = [
        \ '# ImageFs (merged): ' . a:ref,
        \ '# path: ' . l:path,
        \ '# <CR>/l open  -/h back  s search  L layers  g goto  R refresh  q quit',
        \ '',
        \ ]
  let l:body_start = len(l:hdr) + 1
  call s:set_browser_lines(l:hdr + l:shown, a:ref, l:path, 'list', l:path, '', '')
  let b:image_inspect_targets = l:targets
  let b:image_inspect_body_start = l:body_start
  if !empty(a:focus)
    let l:want = substitute(s:basename(a:focus), '/$', '', '')
    let l:i = 0
    while l:i < len(l:targets)
      if substitute(s:basename(l:targets[l:i].path), '/$', '', '') ==# l:want
        call cursor(l:body_start + l:i, 1) | return
      endif
      let l:i += 1
    endwhile
  endif
  call cursor(l:body_start, 1)
endfunction

function! s:render_file(ref, path, return_path) abort
  let l:content = s:run('cat ' . s:shellesc(a:ref) . ' ' . s:shellesc(a:path))
  if empty(l:content) && v:shell_error | return | endif
  let l:hdr = [
        \ '# ImageFs file (merged): ' . a:ref,
        \ '# path: ' . a:path,
        \ '# -/h back  s search  L layers  q quit',
        \ '',
        \ ]
  call s:set_browser_lines(l:hdr + s:file_body_lines(l:content), a:ref, a:path, 'file', a:return_path, '', '')
  let b:image_inspect_targets = []
  let b:image_inspect_body_start = len(l:hdr) + 1
endfunction

function! s:render_search(ref, query, from_path) abort
  let l:under = empty(a:from_path) ? '/' : a:from_path
  let l:hits = s:run('find ' . s:shellesc(a:ref) . ' ' . s:shellesc(a:query) . ' ' . s:shellesc(l:under))
  if empty(l:hits) && v:shell_error | return | endif
  let [l:shown, l:targets] = s:search_view(l:hits)
  let l:hdr = [
        \ '# ImageFs search (merged): ' . a:ref,
        \ '# query: ' . a:query . '  under: ' . l:under,
        \ '# <CR>/l open  -/h back  s new search  L layers  q quit',
        \ '',
        \ ]
  let l:body_start = len(l:hdr) + 1
  let l:body = empty(l:shown) ? ['(no matches)'] : l:shown
  call s:set_browser_lines(l:hdr + l:body, a:ref, l:under, 'search', l:under, a:query, '')
  let b:image_inspect_targets = l:targets
  let b:image_inspect_body_start = l:body_start
  call cursor(l:body_start, 1)
endfunction

function! s:render_layers(ref, focus_idx) abort
  echomsg 'image-inspect: loading layers (cached after first extract)…'
  let l:rows = s:run('layers ' . s:shellesc(a:ref))
  if empty(l:rows) | return | endif
  let l:shown = []
  let l:targets = []
  for l:line in l:rows
    if l:line =~# '^#' || empty(l:line) | continue | endif
    let l:parts = split(l:line, "\t", 1)
    if len(l:parts) < 3 | continue | endif
    let l:idx = l:parts[0]
    let l:digest = substitute(l:parts[1], '^sha256:', '', '')
    let l:short = l:digest[0:11]
    let l:size = s:human_size(l:parts[2])
    let l:created = get(l:parts, 3, '')
    if len(l:created) > 72
      let l:created = l:created[0:68] . '...'
    endif
    call add(l:shown, printf('L%-3s %s  %6s  %s', l:idx, l:short, l:size, l:created))
    call add(l:targets, {'typ': 'layer', 'path': l:idx, 'layer': l:idx})
  endfor
  let l:hdr = [
        \ '# ImageLayers: ' . a:ref,
        \ '# <CR>/l open layer  F merged fs  q quit',
        \ '# index  digest      size    created_by',
        \ '',
        \ ]
  let l:body_start = len(l:hdr) + 1
  let l:body = empty(l:shown) ? ['(no layers)'] : l:shown
  call s:set_browser_lines(l:hdr + l:body, a:ref, '/', 'layers', '/', '', '')
  let b:image_inspect_targets = l:targets
  let b:image_inspect_body_start = l:body_start
  if !empty(a:focus_idx)
    let l:i = 0
    while l:i < len(l:targets)
      if l:targets[l:i].layer ==# a:focus_idx
        call cursor(l:body_start + l:i, 1) | return
      endif
      let l:i += 1
    endwhile
  endif
  call cursor(l:body_start, 1)
endfunction

function! s:render_layer_dir(ref, layer, path, focus) abort
  let l:path = empty(a:path) ? '/' : a:path
  let l:listing = s:run('layer-fs ' . s:shellesc(a:ref) . ' ' . s:shellesc(a:layer) . ' ' . s:shellesc(l:path) . ' 1')
  if empty(l:listing) | return | endif
  let [l:shown, l:targets] = s:listing_view(l:listing, l:path)
  let l:hdr = [
        \ '# ImageLayer ' . a:layer . ': ' . a:ref,
        \ '# path: ' . l:path,
        \ '# <CR>/l open  -/h back  s search  L layers  F merged  q quit',
        \ '',
        \ ]
  let l:body_start = len(l:hdr) + 1
  call s:set_browser_lines(l:hdr + l:shown, a:ref, l:path, 'layer-list', l:path, '', a:layer)
  let b:image_inspect_targets = l:targets
  let b:image_inspect_body_start = l:body_start
  if !empty(a:focus)
    let l:want = substitute(s:basename(a:focus), '/$', '', '')
    let l:i = 0
    while l:i < len(l:targets)
      if substitute(s:basename(l:targets[l:i].path), '/$', '', '') ==# l:want
        call cursor(l:body_start + l:i, 1) | return
      endif
      let l:i += 1
    endwhile
  endif
  call cursor(l:body_start, 1)
endfunction

function! s:render_layer_file(ref, layer, path, return_path) abort
  let l:content = s:run('layer-cat ' . s:shellesc(a:ref) . ' ' . s:shellesc(a:layer) . ' ' . s:shellesc(a:path))
  if empty(l:content) && v:shell_error | return | endif
  let l:hdr = [
        \ '# ImageLayer ' . a:layer . ' file: ' . a:ref,
        \ '# path: ' . a:path,
        \ '# -/h back  L layers  F merged  q quit',
        \ '',
        \ ]
  call s:set_browser_lines(l:hdr + s:file_body_lines(l:content), a:ref, a:path, 'layer-file', a:return_path, '', a:layer)
  let b:image_inspect_targets = []
  let b:image_inspect_body_start = len(l:hdr) + 1
endfunction

function! s:render_layer_search(ref, layer, query, from_path) abort
  let l:under = empty(a:from_path) ? '/' : a:from_path
  let l:hits = s:run('layer-find ' . s:shellesc(a:ref) . ' ' . s:shellesc(a:layer) . ' ' . s:shellesc(a:query) . ' ' . s:shellesc(l:under))
  if empty(l:hits) && v:shell_error | return | endif
  let [l:shown, l:targets] = s:search_view(l:hits)
  let l:hdr = [
        \ '# ImageLayer ' . a:layer . ' search: ' . a:ref,
        \ '# query: ' . a:query . '  under: ' . l:under,
        \ '# <CR>/l open  -/h back  s new search  L layers  q quit',
        \ '',
        \ ]
  let l:body_start = len(l:hdr) + 1
  let l:body = empty(l:shown) ? ['(no matches)'] : l:shown
  call s:set_browser_lines(l:hdr + l:body, a:ref, l:under, 'layer-search', l:under, a:query, a:layer)
  let b:image_inspect_targets = l:targets
  let b:image_inspect_body_start = l:body_start
  call cursor(l:body_start, 1)
endfunction

function! image_inspect#meta(...) abort
  let l:ref = image_inspect#ensure_ref(get(a:000, 0, ''))
  if empty(l:ref) | return | endif
  let l:lines = s:run('--no-remote-tags meta ' . s:shellesc(l:ref))
  if empty(l:lines) | return | endif
  call s:open_buf('image-meta://' . l:ref, l:lines, 'json')
endfunction

function! image_inspect#history(...) abort
  let l:ref = image_inspect#ensure_ref(get(a:000, 0, ''))
  if empty(l:ref) | return | endif
  let l:lines = s:run('--no-remote-tags history ' . s:shellesc(l:ref))
  if empty(l:lines) | return | endif
  call s:open_buf('image-history://' . l:ref, l:lines, 'dockerfile')
endfunction

function! image_inspect#inspect(...) abort
  let l:ref = image_inspect#ensure_ref(get(a:000, 0, ''))
  if empty(l:ref) | return | endif
  let l:meta = s:run('--no-remote-tags meta ' . s:shellesc(l:ref))
  if empty(l:meta) | return | endif
  let l:lines = [
        \ '# ImageInspect: ' . l:ref,
        \ '# Commands: :ImageMeta :ImageHistory :ImageFs :ImageLayers :ImageFind :ImageExport',
        \ '# Keys: m=meta  h=history  f=fs  L=layers  e=export  q=quit',
        \ '',
        \ ] + l:meta
  call s:open_buf('image-inspect://' . l:ref, l:lines, 'json')
  let b:image_inspect_ref = l:ref
  nnoremap <buffer> <silent> m :call image_inspect#meta(b:image_inspect_ref)<CR>
  nnoremap <buffer> <silent> h :call image_inspect#history(b:image_inspect_ref)<CR>
  nnoremap <buffer> <silent> f :call image_inspect#fs(b:image_inspect_ref, '/')<CR>
  nnoremap <buffer> <silent> L :call image_inspect#layers(b:image_inspect_ref)<CR>
  nnoremap <buffer> <silent> e :call image_inspect#export(b:image_inspect_ref)<CR>
endfunction

function! image_inspect#fs(...) abort
  let l:ref = image_inspect#ensure_ref(get(a:000, 0, ''))
  if empty(l:ref) | return | endif
  let l:path = get(a:000, 1, '/')
  if empty(l:path) | let l:path = '/' | endif
  call s:render_dir(l:ref, l:path, '')
endfunction

function! image_inspect#layers(...) abort
  let l:ref = image_inspect#ensure_ref(get(a:000, 0, ''))
  if empty(l:ref) | return | endif
  call s:render_layers(l:ref, '')
endfunction

function! image_inspect#layers_cmd(...) abort
  if a:0 >= 2
    call call('image_inspect#layer_fs', a:000)
  else
    call call('image_inspect#layers', a:000)
  endif
endfunction

function! image_inspect#layer_fs(...) abort
  let l:ref = image_inspect#ensure_ref(get(a:000, 0, ''))
  if empty(l:ref) | return | endif
  let l:layer = get(a:000, 1, '')
  if empty(l:layer)
    echohl ErrorMsg | echomsg 'image-inspect: layer index required' | echohl None
    return
  endif
  let l:path = get(a:000, 2, '/')
  call s:render_layer_dir(l:ref, l:layer, empty(l:path) ? '/' : l:path, '')
endfunction

function! image_inspect#browser_enter() abort
  if !exists('b:image_inspect_ref') | return | endif
  let l:mode = get(b:, 'image_inspect_mode', '')
  if l:mode ==# 'file' || l:mode ==# 'layer-file' | return | endif
  let l:t = s:current_target()
  if empty(l:t) | return | endif
  if l:mode ==# 'layers'
    call s:render_layer_dir(b:image_inspect_ref, l:t.layer, '/', '')
    return
  endif
  if l:t.path ==# '..'
    call image_inspect#browser_back()
    return
  endif
  let l:path = l:t.path
  let l:layer = get(b:, 'image_inspect_layer', '')
  let l:as_dir = l:t.typ ==# 'd' || l:path =~# '/$'
  if l:mode ==# 'layer-list' || l:mode ==# 'layer-search'
    if l:as_dir
      let l:p = substitute(l:path, '/$', '', '')
      if empty(l:p) | let l:p = '/' | endif
      call s:render_layer_dir(b:image_inspect_ref, l:layer, l:p, '')
    else
      call s:render_layer_file(b:image_inspect_ref, l:layer, l:path, get(b:, 'image_inspect_path', s:parent_path(l:path)))
    endif
    return
  endif
  " Symlink→dir paths end with '/' from the CLI.
  if l:as_dir
    let l:p = substitute(l:path, '/$', '', '')
    if empty(l:p) | let l:p = '/' | endif
    call s:render_dir(b:image_inspect_ref, l:p, '')
  else
    call s:render_file(b:image_inspect_ref, l:path, get(b:, 'image_inspect_path', s:parent_path(l:path)))
  endif
endfunction

function! image_inspect#browser_back() abort
  if !exists('b:image_inspect_ref') | return | endif
  let l:mode = get(b:, 'image_inspect_mode', 'list')
  let l:path = get(b:, 'image_inspect_path', '/')
  let l:ret = get(b:, 'image_inspect_return_path', '/')
  let l:layer = get(b:, 'image_inspect_layer', '')
  if l:mode ==# 'layers' | return | endif
  if l:mode ==# 'layer-file' || l:mode ==# 'layer-search'
    let l:focus = l:mode ==# 'layer-file' ? l:path : ''
    call s:render_layer_dir(b:image_inspect_ref, l:layer, l:ret, l:focus)
    return
  endif
  if l:mode ==# 'layer-list'
    if l:path ==# '/'
      call s:render_layers(b:image_inspect_ref, l:layer)
      return
    endif
    call s:render_layer_dir(b:image_inspect_ref, l:layer, s:parent_path(l:path), l:path)
    return
  endif
  if l:mode ==# 'file' || l:mode ==# 'search'
    let l:focus = l:mode ==# 'file' ? l:path : ''
    call s:render_dir(b:image_inspect_ref, l:ret, l:focus)
    return
  endif
  if l:path ==# '/' | return | endif
  call s:render_dir(b:image_inspect_ref, s:parent_path(l:path), l:path)
endfunction

function! image_inspect#fs_enter() abort
  call image_inspect#browser_enter()
endfunction

function! image_inspect#fs_back() abort
  call image_inspect#browser_back()
endfunction

function! image_inspect#fs_parent() abort
  call image_inspect#browser_back()
endfunction

function! image_inspect#browser_search(...) abort
  let l:ref = get(b:, 'image_inspect_ref', '')
  if empty(l:ref)
    let l:ref = image_inspect#resolve_ref('')
  endif
  if empty(l:ref) | return | endif
  let l:query = get(a:000, 0, '')
  if empty(l:query)
    let l:query = input('Search: ')
  endif
  if empty(l:query) | return | endif
  let l:mode = get(b:, 'image_inspect_mode', '')
  let l:under = '/'
  if (l:mode ==# 'list' || l:mode ==# 'layer-list') && exists('b:image_inspect_path')
    let l:under = b:image_inspect_path
  elseif exists('b:image_inspect_return_path')
    let l:under = b:image_inspect_return_path
  endif
  if index(['layer-list', 'layer-file', 'layer-search', 'layers'], l:mode) >= 0
    let l:layer = get(b:, 'image_inspect_layer', '')
    if l:mode ==# 'layers'
      let l:t = s:current_target()
      if !empty(l:t) && has_key(l:t, 'layer')
        let l:layer = l:t.layer
      else
        let l:layer = input('Layer index to search: ')
      endif
      let l:under = '/'
    endif
    if empty(l:layer) | return | endif
    call s:render_layer_search(l:ref, l:layer, l:query, l:under)
    return
  endif
  call s:render_search(l:ref, l:query, l:under)
endfunction

function! image_inspect#fs_search(...) abort
  call call('image_inspect#browser_search', a:000)
endfunction

function! image_inspect#browser_goto(...) abort
  let l:ref = get(b:, 'image_inspect_ref', '')
  if empty(l:ref)
    let l:ref = image_inspect#resolve_ref('')
  endif
  if empty(l:ref) | return | endif
  let l:path = get(a:000, 0, '')
  if empty(l:path)
    let l:path = input('Go to path: ', get(b:, 'image_inspect_path', '/'))
  endif
  if empty(l:path) | return | endif
  if l:path !~# '^/' | let l:path = '/' . l:path | endif
  let l:mode = get(b:, 'image_inspect_mode', '')
  let l:layer = get(b:, 'image_inspect_layer', '')
  if index(['layer-list', 'layer-file', 'layer-search'], l:mode) >= 0
    let l:listing = s:run('layer-fs ' . s:shellesc(l:ref) . ' ' . s:shellesc(l:layer) . ' ' . s:shellesc(l:path) . ' 1')
    if !empty(l:listing)
      call s:render_layer_dir(l:ref, l:layer, l:path, '')
      return
    endif
    call s:render_layer_file(l:ref, l:layer, l:path, s:parent_path(l:path))
    return
  endif
  let l:listing = s:run('fs ' . s:shellesc(l:ref) . ' ' . s:shellesc(l:path) . ' 1')
  if !empty(l:listing)
    call s:render_dir(l:ref, l:path, '')
    return
  endif
  call s:render_file(l:ref, l:path, s:parent_path(l:path))
endfunction

function! image_inspect#fs_goto(...) abort
  call call('image_inspect#browser_goto', a:000)
endfunction

function! image_inspect#browser_refresh() abort
  if !exists('b:image_inspect_ref') | return | endif
  let l:mode = get(b:, 'image_inspect_mode', 'list')
  let l:layer = get(b:, 'image_inspect_layer', '')
  if l:mode ==# 'layers'
    call s:render_layers(b:image_inspect_ref, l:layer)
  elseif l:mode ==# 'layer-search' && !empty(get(b:, 'image_inspect_query', ''))
    call s:render_layer_search(b:image_inspect_ref, l:layer, b:image_inspect_query, get(b:, 'image_inspect_path', '/'))
  elseif l:mode ==# 'layer-file'
    call s:render_layer_file(b:image_inspect_ref, l:layer, b:image_inspect_path, get(b:, 'image_inspect_return_path', '/'))
  elseif l:mode ==# 'layer-list'
    call s:render_layer_dir(b:image_inspect_ref, l:layer, get(b:, 'image_inspect_path', '/'), '')
  elseif l:mode ==# 'search' && !empty(get(b:, 'image_inspect_query', ''))
    call s:render_search(b:image_inspect_ref, b:image_inspect_query, get(b:, 'image_inspect_path', '/'))
  elseif l:mode ==# 'file'
    call s:render_file(b:image_inspect_ref, b:image_inspect_path, get(b:, 'image_inspect_return_path', '/'))
  else
    call s:render_dir(b:image_inspect_ref, get(b:, 'image_inspect_path', '/'), '')
  endif
endfunction

function! image_inspect#fs_refresh() abort
  call image_inspect#browser_refresh()
endfunction

function! image_inspect#find(...) abort
  let l:ref = ''
  let l:pattern = ''
  let l:path = '/'
  if a:0 >= 2
    let l:ref = a:1
    let l:pattern = a:2
    let l:path = get(a:000, 2, '/')
  elseif a:0 == 1
    let l:pattern = a:1
  endif
  let l:ref = image_inspect#ensure_ref(l:ref)
  if empty(l:ref) | return | endif
  if empty(l:pattern)
    let l:pattern = input('Search image files: ')
  endif
  if empty(l:pattern) | return | endif
  call s:render_search(l:ref, l:pattern, empty(l:path) ? '/' : l:path)
endfunction

function! image_inspect#export(...) abort
  let l:ref = image_inspect#ensure_ref(get(a:000, 0, ''))
  if empty(l:ref) | return | endif
  let l:outdir = get(a:000, 1, '')
  let l:args = '--no-remote-tags export ' . s:shellesc(l:ref)
  if !empty(l:outdir)
    let l:args .= ' ' . s:shellesc(l:outdir)
  endif
  let l:lines = s:run(l:args)
  if empty(l:lines) | return | endif
  echomsg 'image-inspect: exported to ' . join(l:lines, ' ')
endfunction
