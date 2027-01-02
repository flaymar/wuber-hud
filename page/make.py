import re,html,sys
K=sys.argv[1] if len(sys.argv)>1 else '' # '' for Wuber HUD, '-companion' for the Companion
def card(c,inner,pad=16): return f'<table style="width:100%;border-collapse:collapse;border:2px solid {c};background-color:#15102a"><tbody><tr><td style="padding:{pad}px;border:2px solid {c};background-color:#15102a">{inner}</td></tr></tbody></table>'
B='#4a3590'
def cell(a,b,w,bg='#15102a'): return f'<td style="width:{w}%;padding:12px;border:1px solid {B};background-color:{bg};vertical-align:top">'+b.replace('@',a)+'</td>'
s=open('body'+K+'.html').read()
s=re.sub(r'\{\{card:(#\w+)\}\}(.*?)\{\{/card\}\}',lambda m:card(m[1],m[2])+'\n<p>&nbsp;</p>',s,flags=re.S)
s=re.sub(r'\{\{head:(.*?)\}\}',lambda m:f'<h2 style="text-align:center"><strong><span style="color:#b78bff">{m[1]}</span></strong></h2>',s)
E_=lambda t:html.escape(t,False)
def two(m):
    r=[l.split('|') for l in m[1].strip().split('\n')];o=''
    for i in range(0,len(r),2): o+='<tr>'+''.join(cell('',f'<strong><span style="color:#ffffff">{E_(a)}</span></strong><br><span style="color:#cfc6ea">{E_(b)}</span>',50) for a,b in r[i:i+2])+'</tr>'
    return f'<table style="width:100%;border-collapse:collapse"><tbody>{o}</tbody></table>\n<p>&nbsp;</p>'
def rows(m):
    o=''
    for l in m[1].strip().split('\n'):
        a,b=l.split('|');A=f'<code>{a}</code>' if a[0]=='/' else f'<strong><span style="color:#ffffff">{E_(a)}</span></strong>'
        o+='<tr>'+cell('',A,34,'#211942')+cell('',f'<span style="color:#cfc6ea">{E_(b)}</span>',66)+'</tr>'
    return f'<table style="width:100%;border-collapse:collapse"><tbody>{o}</tbody></table>\n<p>&nbsp;</p>'
s=re.sub(r'\{\{two\}\}(.*?)\{\{/two\}\}',two,s,flags=re.S);s=re.sub(r'\{\{rows\}\}(.*?)\{\{/rows\}\}',rows,s,flags=re.S)
open('description'+K+'.html','w').write(s)
p=re.sub(r'<p><strong>\[ PICTURE \d: (.*?) \]</strong></p>',r'<p><img src="\1" style="max-width:100%"></p>',s)
open('preview'+K+'.html','w').write('<meta charset=utf8><style>body{margin:0;background:#0d0d0d;color:#bbb;font:16px/1.55 Lato,Inter,sans-serif;width:836px;padding:20px}a{color:#f16436}code{background:#333;padding:2px 6px;border-radius:3px;color:#eee}p{margin:0 0 14px}</style>'+p)
print(len(s))
