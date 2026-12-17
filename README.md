# MT5 Breakout EA 1 — RangeBreakoutEMA

MetaTrader 5 Expert Advisor: range-box breakout with an EMA-based stop, a 1:1 partial take profit and an EMA trailing stop.

## Strategy

1. **Box**: on every new candle, take the last 100 closed candles. Centre = mean close. Upper / lower band = centre ± 4 × ATR(100).
2. **Activation**: at least 90% of those candles closed inside the band **and** the price is "unchanged": |close[1] − close[100]| ≤ 0.5 × ATR(100).
3. **Entries**: price touches the upper band → BUY; lower band → SELL. Price must return inside the band before the same side can trigger again. After a BUY, no SELL for 75 candles (and vice versa).
4. **Exits**: SL = EMA(100) at entry. TP1 = same distance from the fill price on the other side. At TP1, half the position is closed (rounded **up** to the lot step: 0.05 → 0.03; 0.01 → full close), then the SL on the rest trails on EMA(50) every candle.

## Protection

- Max spread; max overshoot beyond the band at entry (15 pts); max fill slippage (15 pts, the trade is closed straight away if exceeded)
- Bar-open gap, tick-spike, large-candle and fast/slow ATR volatility filters with a cooldown
- Economic-calendar news filter (live/demo only — the calendar is not available in the Strategy Tester)
- Currency exposure: no new trade that adds same-direction exposure to a currency already held (long EURUSD open → long GBPUSD / short USDJPY blocked). Only forex symbols count; indices, stocks and other CFDs are ignored.

## Install

Copy `RangeBreakoutEMA.mq5` to `MQL5/Experts/`, compile in MetaEditor, attach to a chart. Every value above is an input parameter.

Points-based inputs (spread, slippage) depend on the symbol's digits — tune them per symbol.
