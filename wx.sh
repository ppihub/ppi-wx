#!/usr/bin/env bash
# NWS hourly forecast -> wx.json ; Open-Meteo fallback ; both down = exit 1, last good file kept
set -u
LAT=42.4267; LON=-82.9115
UA="ppi-wx (info@philpitters.com)"
NOW=$(date -u +%FT%TZ)
get(){ curl -fsS --retry 4 --retry-delay 3 --max-time 30 -H "User-Agent: $UA" -H "Accept: application/geo+json" "$1"; }
ok(){ jq -e '(.updateTime|type=="string") and (.n>=48) and (.periods[0].temp|type=="number")' "$1" >/dev/null 2>&1; }
nws(){
  local P H
  P=$(get "${WX_NWS_POINTS:-https://api.weather.gov/points/$LAT,$LON}") || return 1
  H=$(echo "$P" | jq -r '.properties.forecastHourly // empty'); [ -n "$H" ] || return 1
  get "${WX_NWS_HOURLY:-$H}" | jq --arg now "$NOW" --arg pt "$LAT,$LON" '{src:"NWS",point:$pt,fetched:$now,updateTime:.properties.updateTime,
    periods:[.properties.periods[]|{t:(.startTime[0:16]),temp:.temperature,pop:(.probabilityOfPrecipitation.value//0),
      wind:((.windSpeed//"0")|capture("(?<n>[0-9]+)")|.n|tonumber),gust:(((.windGust//"0")|tostring|capture("(?<n>[0-9]+)")|.n|tonumber)),short:.shortForecast}]}
    |.n=(.periods|length)' > wx.tmp || return 1
  ok wx.tmp
}
om(){
  get "${WX_OM:-https://api.open-meteo.com/v1/forecast?latitude=$LAT&longitude=$LON&hourly=temperature_2m,precipitation_probability,wind_speed_10m,wind_gusts_10m,weather_code&temperature_unit=fahrenheit&wind_speed_unit=mph&timezone=America%2FDetroit&forecast_days=7}" \
  | jq --arg now "$NOW" --arg pt "$LAT,$LON" '.hourly as $h|{src:"OPEN-METEO",point:$pt,fetched:$now,updateTime:$now,
    periods:[range(0;($h.time|length))|{t:$h.time[.],temp:$h.temperature_2m[.],pop:($h.precipitation_probability[.]//0),
      wind:$h.wind_speed_10m[.],gust:$h.wind_gusts_10m[.],short:("code "+($h.weather_code[.]|tostring))}]}|.n=(.periods|length)' > wx.tmp || return 1
  ok wx.tmp
}
# ---- added 1/2/2027: rain already fallen + forecast amounts. Each part is fail-soft: a miss leaves its key out of wx.json, it never blocks the forecast.
R2='def r2: (.*100|round)/100;'
NOWL=$(TZ=America/Detroit date +%FT%H:00)
# past: the last 24 hours, hour by hour (Open-Meteo; pr = all precipitation as water, sn = snow depth, inches). fc6: the same source's forecast in 6-hour blocks (fallback for amt).
past(){
  get "${WX_OM_RAIN:-https://api.open-meteo.com/v1/forecast?latitude=$LAT&longitude=$LON&hourly=precipitation,snowfall&precipitation_unit=inch&timezone=America%2FDetroit&past_days=2&forecast_days=7}" > om.tmp || return 1
  jq --arg nl "$NOWL" "$R2"'.hourly as $h|[range(0;($h.time|length))|{t:$h.time[.],pr:($h.precipitation[.]//0),sn:($h.snowfall[.]//0)}] as $all
    |($all|map(select(.t<=$nl))|.[-24:]) as $d
    |{src:"OPEN-METEO",thru:$nl,in6:($d[-6:]|map(.pr)|add|r2),in12:($d[-12:]|map(.pr)|add|r2),in24:($d|map(.pr)|add|r2),snow24:($d|map(.sn)|add|r2),
      last:([$d[]|select(.pr>=0.01)|.t]|last),hours:$d}' om.tmp > past.tmp || return 1
  jq -e '(.hours|length)==24 and (.in24|type=="number")' past.tmp >/dev/null 2>&1
}
fc6(){
  jq --arg nl "$NOWL" "$R2"'.hourly as $h|[range(0;($h.time|length))|{t:$h.time[.],pr:($h.precipitation[.]//0),sn:($h.snowfall[.]//0)}|select(.t>$nl)
      |.b=((((.t+":00Z")|fromdateiso8601)-3600)/21600|floor*21600)]
    |group_by(.b)|map({t:(.[0].b|strftime("%Y-%m-%dT%H:%M")),h:6,qpf:(map(.pr)|add|r2),snow:(map(.sn)|add|r2)}) as $b
    |{src:"OPEN-METEO",qpf:($b|map({t,h,in:.qpf})),snow:($b|map({t,h,in:.snow})),ice:[]}' om.tmp > amt.tmp || return 1
  jq -e '(.qpf|length)>=4' amt.tmp >/dev/null 2>&1
}
# amt: NWS forecast amounts as NWS issues them (blocks, usually 6 h): qpf = liquid, snow, ice, inches; t = local start of the block
amt(){
  local G
  G=$(echo "${PTS:-}" | jq -r '.properties.forecastGridData // empty' 2>/dev/null); [ -n "$G" ] || return 1
  get "${WX_NWS_GRID:-$G}" | TZ=America/Detroit jq "$R2"'
    def dur: capture("^P(?:(?<d>[0-9]+)D)?(?:T(?<h>[0-9]+)H)?")|(((.d//"0")|tonumber)*24+((.h//"0")|tonumber));
    def blk: [(.values//[])[]|(.validTime|split("/")) as $v|{t:(($v[0][0:19]+"Z")|fromdateiso8601|strflocaltime("%Y-%m-%dT%H:%M")),h:($v[1]|dur),in:(((.value//0)/25.4)|r2)}];
    .properties|{src:"NWS",qpf:(.quantitativePrecipitation|blk),snow:(.snowfallAmount|blk),ice:(.iceAccumulation|blk)}' > amt.tmp || return 1
  jq -e '(.qpf|length)>=4' amt.tmp >/dev/null 2>&1
}
# gauge: the nearest NWS station's own rain gauge, last 24 h (a check on past; a station that reports nothing reads nval 0, which is NOT the same as dry)
gauge(){
  local S ID
  S=$(echo "${PTS:-}" | jq -r '.properties.observationStations // empty' 2>/dev/null); [ -n "$S" ] || return 1
  ID=$(get "${WX_NWS_STATIONS:-$S}" | jq -r '.features[0].properties.stationIdentifier // empty') ; [ -n "$ID" ] || return 1
  get "${WX_NWS_OBS:-https://api.weather.gov/stations/$ID/observations?start=$(date -u -d '24 hours ago' +%FT%TZ)}" | jq --arg id "$ID" "$R2"'
    [.features[].properties|{ts:.timestamp,mm:.precipitationLastHour.value,txt:.textDescription}] as $o
    |($o|map(select(.mm!=null))|group_by(.ts[0:13])|map(map(.mm)|max)) as $hr
    |{station:$id,n:($o|length),nval:($hr|length),in24:((($hr|add)//0)/25.4|r2),now:($o[0].txt),at:($o[0].ts)}' > gauge.tmp || return 1
  jq -e '.n>=1' gauge.tmp >/dev/null 2>&1
}
extras(){
  PTS=$(get "${WX_NWS_POINTS:-https://api.weather.gov/points/$LAT,$LON}" 2>/dev/null) || PTS=""
  local E="{}"
  if past; then E=$(jq -n --argjson e "$E" --slurpfile x past.tmp '$e+{past:$x[0]}'); PAST=ok; else PAST=miss; fi
  if amt; then AMT=NWS; elif [ -s om.tmp ] && fc6; then AMT=OM; else AMT=miss; fi
  [ "$AMT" = miss ] || E=$(jq -n --argjson e "$E" --slurpfile x amt.tmp '$e+{amt:$x[0]}')
  if gauge; then E=$(jq -n --argjson e "$E" --slurpfile x gauge.tmp '$e+{gauge:$x[0]}'); GA=ok; else GA=miss; fi
  echo "$E" > ex.tmp
  jq -s '.[0]+.[1]' wx.tmp ex.tmp > wx2.tmp && ok wx2.tmp && mv wx2.tmp wx.tmp
  echo "extras past=$PAST amt=$AMT gauge=$GA"
}
if nws || om; then extras || echo "extras failed - forecast kept"; mv wx.tmp wx.json; rm -f om.tmp past.tmp amt.tmp gauge.tmp ex.tmp wx2.tmp; echo "ok $(jq -r '.src+" "+(.n|tostring)' wx.json)"; else rm -f wx.tmp; echo "both sources down - wx.json kept"; exit 1; fi
