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
if nws || om; then mv wx.tmp wx.json; echo "ok $(jq -r '.src+" "+(.n|tostring)' wx.json)"; else rm -f wx.tmp; echo "both sources down - wx.json kept"; exit 1; fi
