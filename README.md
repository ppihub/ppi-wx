# ppi-wx
Hourly weather relay for the PPI yard (NWS, Open-Meteo fallback). Read: wx.json

- `periods[]` hourly forecast: t (local), temp F, pop %, wind, gust, short
- `past` rain already fallen, last 24 h (Open-Meteo): in6 / in12 / in24 inches of water, snow24 inches of snow, last = last wet hour, hours[] {t, pr, sn}
- `amt` forecast amounts in blocks (NWS; Open-Meteo fallback): qpf / snow / ice [{t local start, h hours, in inches}]
- `gauge` nearest NWS station rain gauge, last 24 h: station, n reports, nval hours with a reading (0 = nothing reported, not proof of dry), in24
- `past`, `amt`, `gauge` are each left out when their source is down; the forecast never waits on them
