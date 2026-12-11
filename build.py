from pathlib import Path
from html import escape as e
from urllib.parse import urljoin
from xml.sax.saxutils import escape as xml
import json
base="https://potustoronu222.github.io/DNS-Manager/"
origin="https://github.com/PoTuStoronu222/DNS-Manager"
author="https://github.com/PoTuStoronu222"
out=Path('site')
paths={'ru':{'home':'','doh':'doh/','crypt':'dnscrypt/','setup':'install/'},'en':{'home':'en/','doh':'en/doh/','crypt':'en/dnscrypt/','setup':'en/install/'}}
copy={
 'ru':{
  'skip':'К содержанию','git':'Исходники на GitHub','about':'Обзор','dohNav':'Настройка DoH','cryptNav':'Настройка DNSCrypt','other':'English','read':'Полная документация','issues':'Сообщить об ошибке','license':'Apache License 2.0',
  'homeTitle':'DNS Manager для OpenWrt: DoH и DNSCrypt в LuCI','homeDesc':'Как настроить защищённый DNS в OpenWrt через LuCI: DoH, DNSCrypt Proxy 2, проверка резолверов, привязки устройств и журнал запросов.',
  'heading':'Защищённый DNS в OpenWrt через LuCI','lead':'DNS Manager помогает настроить HTTPS DNS Proxy или DNSCrypt Proxy 2, проверить резолверы до переключения и разобраться, куда роутер отправляет DNS-запросы.',
  'install':'Открыть инструкцию установки','demoAlt':'Обзор DNS Manager: маршрут запроса к резолверу и ответ из кэша DNSCrypt','motion':'Показать или скрыть демо','demoCap':'Демонстрационные данные. Нажмите на изображение, чтобы открыть GIF в полном размере.',
  'pick':'Какой движок выбрать','dohCard':'Если нужны отдельные DoH-слоты, DNS для разных устройств и автозамена серверов из каталога.','cryptCard':'Если нужен общий набор DNSCrypt и DoH или режим только DNSCrypt, с выбором сервера самим движком.',
  'tools':'Что можно проверить','toolsText':'В каталоге можно проверить отдельный резолвер или группу без изменения текущих DNS. В журнале DNSCrypt видно, ответил ли внешний сервер или сработал кэш, если журналирование включено. Запись dnsmasq показывает приём запроса, но не измеряет задержку.',
  'doh':{
   'title':'Как настроить DoH в OpenWrt через LuCI','desc':'Настройка DNS-over-HTTPS в OpenWrt с HTTPS DNS Proxy: установка, выбор профиля, DoH-слоты, разовая проверка и автоопрос.',
   'lead':'HTTPS DNS Proxy шифрует запросы от роутера до резолвера. DNS Manager добавляет в LuCI каталог, профили, отдельные DoH-слоты и диагностику.',
   'stepsTitle':'Настройка DNS-over-HTTPS','steps':['Установите DNS Manager по инструкции в README. Затем откройте <b>LuCI → Службы → DNS Manager</b>.','Откройте <b>Защищённый DNS</b>, выберите <b>HTTPS DNS Proxy</b>, затем профиль или свой набор и примените его. Профиль выбирается отдельно от движка.','Нажмите <b>Проверить текущие DNS</b>. Чтобы сначала проверить конкретный сервер, используйте <b>Каталог DNS</b>: тест не меняет выбранный набор.'],
   'featuresTitle':'Проверка, автозамена и разные DNS для устройств','features':'В общем наборе до шести DoH-слотов. На вкладке <b>Устройства</b> можно привязать устройство к слоту. В <b>Сеть → Сетевой тюнинг</b> проверка и автозамена настраиваются отдельно. Собственные и системные DoH-серверы автоматически не заменяются.',
   'note':'Если dnsmasq настроен на параллельный опрос, запрос без ответа в кэше отправляется всем подходящим серверам. Это не проверка доступности и не стратегия DNSCrypt.',
  },
  'crypt':{
   'title':'Как настроить DNSCrypt Proxy 2 в OpenWrt через LuCI','desc':'Настройка DNSCrypt Proxy 2 в OpenWrt: режимы DNSCrypt и DoH, выбор сервера, подписанный каталог и журнал запросов в LuCI.',
   'lead':'DNSCrypt Proxy 2 использует общий набор серверов. Вы можете разрешить DNSCrypt и DoH вместе или оставить только DNSCrypt.',
   'stepsTitle':'Настройка DNSCrypt Proxy 2','steps':['Установите DNS Manager по инструкции в README. Откройте <b>LuCI → Службы → DNS Manager</b>.','В разделе <b>Защищённый DNS</b> выберите <b>DNSCrypt Proxy 2</b>. Укажите протокол, стратегию и профиль или собственный набор, затем примените настройки.','Нажмите <b>Проверить DNS</b>. Включите журналирование запросов, если хотите видеть задержку, источник ответа или отметку о кэше.'],
   'featuresTitle':'Автоподбор и контроль ответа','features':'Вручную можно выбрать до шести серверов. В профиле <b>Без фильтрации</b> можно включить автоподбор из подписанного публичного каталога. Проверка DNS может перезапустить службу после повторного сбоя при рабочем интернете, но не подменяет профиль.',
   'note':'В режиме «Только DNSCrypt» DoH-записи в каталоге доступны для просмотра, но не для добавления в набор. Для привязок устройств к отдельным слотам используйте HTTPS DNS Proxy.',
  }},
 'en':{
  'skip':'Skip to content','git':'Source on GitHub','about':'Overview','dohNav':'Set up DoH','cryptNav':'Set up DNSCrypt','other':'Русский','read':'Full documentation','issues':'Report an issue','license':'Apache License 2.0',
  'homeTitle':'DNS Manager for OpenWrt: DoH and DNSCrypt in LuCI','homeDesc':'Configure encrypted DNS on OpenWrt with LuCI: DNS over HTTPS, DNSCrypt Proxy 2, resolver tests, device assignments, and query logs.',
  'heading':'Encrypted DNS on OpenWrt, configured in LuCI','lead':'Set up HTTPS DNS Proxy or DNSCrypt Proxy 2, test resolvers before switching, and see how your router handles DNS queries.',
  'install':'Open the installation guide','demoAlt':'DNS Manager overview showing a query to an upstream resolver and an answer from the DNSCrypt cache','motion':'Show or hide the demo','demoCap':'Sample data. Select the image to open the full-size GIF. Interface labels are translated for the demo.',
  'pick':'Choose an engine','dohCard':'Use separate DoH slots, assign devices to different DNS servers, and enable automatic replacement for eligible resolvers.','cryptCard':'Use a shared set of DNSCrypt and DoH resolvers or a DNSCrypt-only set. The engine selects an available server.',
  'tools':'See what your DNS is doing','toolsText':'Test one resolver or a group in the catalog without changing your DNS settings. With query logging enabled, the DNSCrypt log can show which resolver replied or whether a response came from cache. The dnsmasq log records incoming queries, not latency.',
  'doh':{
   'title':'How to set up DoH on OpenWrt through LuCI','desc':'Configure DNS over HTTPS on OpenWrt with HTTPS DNS Proxy: installation, profiles, per-device DoH slots, and resolver checks.',
   'lead':'HTTPS DNS Proxy encrypts DNS queries between the router and the resolver. DNS Manager provides a catalog, profiles, separate DoH slots, and diagnostics in LuCI.',
   'stepsTitle':'Set up DNS over HTTPS','steps':['Install DNS Manager using the README, then open <b>LuCI → Services → DNS Manager</b>.','Open <b>Secure DNS</b>, choose <b>HTTPS DNS Proxy</b>, then apply a profile or your own set. Engine selection and profile application are separate steps.','Select <b>Check current DNS</b>. To test an individual resolver before switching, use the <b>DNS catalog</b>. Testing does not change the active set.'],
   'featuresTitle':'Checks, replacement, and device assignments','features':'The shared set has up to six DoH slots. Assign a device to a slot under <b>Devices</b>. Set up checks and automatic replacement separately under <b>Network → Network tuning</b>. Custom and system DoH servers are not replaced automatically.',
   'note':'With parallel queries enabled in dnsmasq, an uncached query is sent to every eligible server. This is not a DNS health check or a DNSCrypt strategy.',
  },
  'crypt':{
   'title':'How to set up DNSCrypt Proxy 2 on OpenWrt through LuCI','desc':'Set up DNSCrypt Proxy 2 on OpenWrt: DNSCrypt-only and mixed modes, resolver selection, signed catalog, and query logs.',
   'lead':'DNSCrypt Proxy 2 uses a shared resolver set. Allow both DNSCrypt and DoH, or choose DNSCrypt only.',
   'stepsTitle':'Set up DNSCrypt Proxy 2','steps':['Install DNS Manager using the README, then open <b>LuCI → Services → DNS Manager</b>.','Under <b>Secure DNS</b>, choose <b>DNSCrypt Proxy 2</b>. Select a protocol, strategy, and profile or custom resolver set, then apply the settings.','Select <b>Check DNS</b>. Enable query logging when you want entries with latency, the responding resolver, or a cache marker.'],
   'featuresTitle':'Automatic selection and health checks','features':'Choose up to six resolvers manually. The <b>No filtering</b> profile can pick from the signed public catalog. After repeated failures, health checks can restart the service if connectivity is available, without changing your profile.',
   'note':'DNSCrypt-only mode lets you view DoH entries without adding them to the set. Use HTTPS DNS Proxy when you need separate DNS slots for devices.',
  }}}
showcase={
 'ru':{
  'title':'Что видно в LuCI','system':'Состояние системы','systemText':'Пинг с роутера, загрузка ЦП и ОЗУ обновляются примерно раз в 5 секунд на открытом «Обзоре». Пинг не проверяет DNS и доступность сайтов. Шкалы меняются плавно, цифры не мигают.',
  'systemAlt':'Карточка Система: индикатор связи, пинг, шкалы ЦП и ОЗУ','journal':'Журнал DNS','journalText':'В журнале DNSCrypt можно выбрать оператора, конкретный резолвер или кэш. В режиме HTTPS DNS Proxy запись dnsmasq показывает приём запроса, а не ответ внешнего резолвера.',
  'journalAlt':'Журнал DNSCrypt с фильтрами операторов и кэша','legend':'Ролики записаны на демонстрационных данных.',
  'dohLog':'Журнал запросов dnsmasq показывает приём запроса, но не имя ответившего внешнего резолвера и не задержку.',
  'cryptLog':'В журнале известных резолверов можно отфильтровать по оператору, а ответы из кэша посмотреть отдельно. «Скрыть клиентов» меняет только вид журнала, не удаляя записи с роутера.'},
 'en':{
  'title':'See LuCI in action','system':'System status','systemText':'Router ping, CPU load and memory refresh about every 5 seconds while Overview is visible. Ping does not test DNS or websites. The meters update smoothly without flashing the numbers.',
  'systemAlt':'System card with connectivity, ping, CPU and memory meters','journal':'DNS query log','journalText':'The DNSCrypt log can be filtered by operator, specific resolver, or cache. In HTTPS DNS Proxy mode, a dnsmasq entry records an incoming query, not an upstream reply.',
  'journalAlt':'DNSCrypt query log with operator and cache filters','legend':'Demos use sample data. Interface labels are translated for the demo.',
  'dohLog':'The dnsmasq query log records incoming queries, not which upstream resolver replied or how long it took.',
  'cryptLog':'Filter known resolvers by operator and cache responses separately. Hide clients changes the log view, not the records on the router.'}}
setup={
 'ru':{'nav':'Установка','button':'Установить','title':'Установка DNS Manager на OpenWrt','desc':'Установка DNS Manager на роутер OpenWrt через SSH: команда для стабильной ветки main, вход в LuCI и обновление.',
 'lead':'Скопируйте команду и выполните её в SSH на роутере OpenWrt от имени root. Кнопка только копирует текст: браузер ничего на роутере не запускает.',
 'copy':'Скопировать команду','copied':'Команда скопирована','fallback':'Команда выделена. Скопируйте её вручную.','manual':'Команда для SSH',
 'after':'После установки','afterText':'Откройте LuCI → Службы → DNS Manager. Выберите движок и примените профиль или свой набор серверов.',
 'update':'Уже установлен?','updateText':'Для обычного обновления откройте Обзор → Версии → Проверить актуальность. DNS-движок обновляется отдельно. Установщик с этой страницы берёт код из main.'},
 'en':{'nav':'Install','button':'Install DNS Manager','title':'Install DNS Manager on OpenWrt','desc':'Install DNS Manager on your OpenWrt router over SSH: copy the main-branch command, open LuCI, and check for updates.',
 'lead':'Copy the command and run it as root in an SSH session on your OpenWrt router. The button only copies the text; your browser does not run anything on the router.',
 'copy':'Copy command','copied':'Command copied','fallback':'Command selected. Copy it manually.','manual':'SSH command',
 'after':'After installation','afterText':'Open LuCI → Services → DNS Manager. Choose an engine, then apply a profile or your own resolver set.',
 'update':'Already installed?','updateText':'For normal updates, go to Overview → Versions → Check for updates. The DNS engine package updates separately. The installer on this page uses the main branch.'}}
install_command="wget -O /tmp/dns-manager-luci.sh https://raw.githubusercontent.com/PoTuStoronu222/DNS-Manager/main/dns-manager-luci.sh && DNS_MANAGER_SOURCE_REF=main sh /tmp/dns-manager-luci.sh install"
def render(lang,key):
 t=copy[lang]; other='en' if lang=='ru' else 'ru'; path=paths[lang][key]; canonical=urljoin(base,path)
 local=lambda k:urljoin(base,paths[lang][k])
 guide=origin+'/blob/main/'+('README.md#установка' if lang=='ru' else 'README.en.md#installation')
 gif='luci-overview'+('-en' if lang=='en' else '')
 gifbase=f'{base}assets/{gif}'
 u=setup[lang]
 title=t['homeTitle'] if key=='home' else u['title'] if key=='setup' else t[key]['title']
 desc=t['homeDesc'] if key=='home' else u['desc'] if key=='setup' else t[key]['desc']
 anchors=''.join(f'<a href="{local(k)}"'+(' aria-current="page"' if k==key else '')+f'>{e(label)}</a>' for k,label in [('home',t['about']),('doh',t['dohNav']),('crypt',t['cryptNav']),('setup',u['nav'])])
 cta=f'<div class="cta"><a class="button primary" href="{local("setup")}">{e(u["button"])}</a><a class="button" href="{origin}">{e(t["git"])}</a></div>'
 copy_js=f'<script src="{base}assets/install.js" defer></script>' if key=='setup' else ''
 langlinks=''.join(f'<link rel="alternate" hreflang="{l}" href="{urljoin(base,paths[l][key])}">' for l in ['ru','en'])+f'<link rel="alternate" hreflang="x-default" href="{urljoin(base,paths["ru"][key])}">'
 q=showcase[lang]
 guide_note='' if key in ['home','setup'] else q['dohLog' if key=='doh' else 'cryptLog']
 def clip(name,alt):
  asset=f"{base}assets/luci-{name}"+('-en' if lang=='en' else '')
  return f'<figure><a href="{asset}.gif"><picture><source media="(prefers-reduced-motion: reduce)" srcset="{asset}.webp"><img src="{asset}.gif" loading="lazy" decoding="async" alt="{e(alt)}"></picture></a></figure>'
 if key=='home':
  content=f"""<section class="hero"><p class="kicker">DNS Manager · OpenWrt / LuCI</p><h1>{e(t['heading'])}</h1><p>{e(t['lead'])}</p>{cta}</section>
  <details class="demo" open><summary>{e(t["motion"])}</summary><figure><a href="{gifbase}.gif"><picture><source media="(prefers-reduced-motion: reduce)" srcset="{gifbase}.webp"><img src="{gifbase}.gif" alt="{e(t['demoAlt'])}" width="1060" height="829" decoding="async"></picture></a><figcaption>{e(t['demoCap'])}</figcaption></figure></details>
  <section class="section"><h2>{e(t['pick'])}</h2><div class="grid"><article class="card"><p class="tag">DNS OVER HTTPS</p><h3>HTTPS DNS Proxy</h3><p>{e(t['dohCard'])}</p><a href="{local('doh')}">{e(t['dohNav'])} →</a></article><article class="card"><p class="tag">DNSCRYPT / DOH</p><h3>DNSCrypt Proxy 2</h3><p>{e(t['cryptCard'])}</p><a href="{local('crypt')}">{e(t['cryptNav'])} →</a></article></div></section>
  <section class="section prose"><h2>{e(t['tools'])}</h2><p>{e(t['toolsText'])}</p></section>
  <section class="section"><h2>{e(q['title'])}</h2><div class="grid dm-showcase"><article class="card"><h3>{e(q['system'])}</h3><p>{e(q['systemText'])}</p>{clip('system',q['systemAlt'])}</article><article class="card"><h3>{e(q['journal'])}</h3><p>{e(q['journalText'])}</p>{clip('journal',q['journalAlt'])}</article></div><p class="note">{e(q['legend'])}</p></section>"""
 elif key=='setup':
  content=f'''<section class="hero"><p class="kicker">DNS Manager · OpenWrt / LuCI</p><h1>{e(u['title'])}</h1><p>{e(u['lead'])}</p></section>
  <section class="section prose"><div class="card dm-command"><h2>{e(u['manual'])}</h2><pre><code id="ssh-command">{e(install_command)}</code></pre>
  <div class="dm-copy-actions"><button hidden type="button" class="button primary" id="copy-command" data-copied="{e(u['copied'])}" data-fallback="{e(u['fallback'])}">{e(u['copy'])}</button><span id="copy-status" role="status"></span></div></div></section>
  <section class="section"><div class="grid"><article class="card"><h2>{e(u['after'])}</h2><p>{e(u['afterText'])}</p><a href="{local('doh')}">{e(t['dohNav'])}</a> · <a href="{local('crypt')}">{e(t['cryptNav'])}</a></article><article class="card"><h2>{e(u['update'])}</h2><p>{e(u['updateText'])}</p><a href="{guide}">{e(t['read'])} →</a></article></div></section>'''
 else:
  c=t[key]; engine='HTTPS DNS Proxy' if key=='doh' else 'DNSCrypt Proxy 2'
  flow=['Устройство','dnsmasq',engine,'Резолвер'] if lang=='ru' else ['Device','dnsmasq',engine,'Resolver']
  diagram='<div class="flow">'+'<b aria-hidden="true">→</b>'.join(f'<span>{e(part)}</span>' for part in flow)+'</div>'
  items=''.join(f'<li>{part}</li>' for part in c['steps'])
  content=f"""<section class="hero"><p class="kicker">DNS Manager · {engine}</p><h1>{e(c['title'])}</h1><p>{e(c['lead'])}</p>{cta}</section>
  {diagram}<section class="section prose"><h2>{e(c['stepsTitle'])}</h2><ol>{items}</ol></section>
  <section class="section prose"><h2>{e(c['featuresTitle'])}</h2><p>{c['features']}</p><p class="note">{e(c['note'])}</p><p>{e(guide_note)}</p></section>"""
 markup=f"""<!doctype html>
<html lang="{lang}">
<head><meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>{e(title)}</title>
<meta name="description" content="{e(desc)}">
<link rel="canonical" href="{canonical}">
{langlinks}
<meta property="og:type" content="website">
<meta property="og:site_name" content="DNS Manager">
<meta property="og:title" content="{e(title)}">
<meta property="og:description" content="{e(desc)}">
<meta property="og:url" content="{canonical}">
<meta property="og:image" content="{gifbase}.webp">
<link rel="stylesheet" href="{base}assets/site.css">
{copy_js}
</head>
<body>
<a class="skip" href="#content">{e(t['skip'])}</a>
<header class="top"><div class="wrap"><a class="brand" href="{local('home')}"><span class="mark" aria-hidden="true">✦<b></b></span>DNS Manager</a><nav aria-label="{('Разделы' if lang=='ru' else 'Sections')}">{anchors}<a class="language" lang="{other}" hreflang="{other}" href="{urljoin(base,paths[other][key])}">{e(t['other'])}</a></nav></div></header>
<main id="content" class="wrap">
{content}
</main>
<footer class="wrap foot"><p>DNS Manager · <a href="{author}">PoTuStoronu222</a> · <a href="{origin}/blob/main/LICENSE">{e(t['license'])}</a></p><p><a href="{guide.split('#')[0]}">{e(t['read'])}</a> · <a href="{origin}/issues">{e(t['issues'])}</a></p></footer>
</body></html>
"""
 dest=out/path/'index.html';dest.parent.mkdir(parents=True,exist_ok=True)
 dest.write_text(markup)
 return canonical
urls=[render(l,k) for l in paths for k in paths[l]]
(out/'sitemap.xml').write_text('<?xml version="1.0" encoding="UTF-8"?>\n<urlset xmlns="http://www.sitemaps.org/schemas/sitemap/0.9">\n'+''.join(f'  <url><loc>{xml(x)}</loc></url>\n' for x in urls)+'</urlset>\n')
(out/'.nojekyll').touch()
