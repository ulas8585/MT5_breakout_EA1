//+------------------------------------------------------------------+
//|                                             RangeBreakoutEMA.mq5 |
//|  Range (box) breakout EA                                         |
//|                                                                  |
//|  LOGIC                                                           |
//|  1. On every new bar, look at the last N closed candles (100).   |
//|     Box centre = mean close (or mid of high/low) of those bars.  |
//|     Upper band = centre + 4 x ATR(100), lower = centre - 4 x ATR.|
//|     If >= 90% of the candles stayed inside the band (and the net |
//|     move over the window is small) the strategy is ACTIVE.       |
//|  2. While active: price reaches the upper band -> BUY,           |
//|     price reaches the lower band -> SELL.                        |
//|     After a BUY no SELL for 75 bars, and vice versa.             |
//|  3. SL = EMA(100) at entry. TP1 = same distance on the other     |
//|     side of the entry price.                                     |
//|  4. At TP1 close half (rounded UP to the lot step; if the rest   |
//|     would be below the minimum lot, close everything), then      |
//|     trail the SL of the remainder on EMA(50) every bar.          |
//|  5. Protection: max spread, entry overshoot limit, fill-slippage |
//|     check, bar-gap filter, tick-spike filter, candle-range       |
//|     filter, short/long ATR volatility filter, economic-calendar  |
//|     news filter.                                                 |
//+------------------------------------------------------------------+
#property copyright   "Range Breakout EMA EA"
#property version     "1.00"
#property description "Range box breakout (4 ATR band, 90% containment) with EMA100 stop, 1:1 partial TP and EMA50 trailing."

#include <Trade\Trade.mqh>

//--- enums
enum ENUM_BOX_CENTER
  {
   BOX_CENTER_MEAN_CLOSE = 0,   // Mean of closes
   BOX_CENTER_MID_HL     = 1    // Midpoint of highest high / lowest low
  };

enum ENUM_INSIDE_MODE
  {
   INSIDE_BY_CLOSE    = 0,      // Candle close inside band
   INSIDE_FULL_CANDLE = 1       // Whole candle (high & low) inside band
  };

enum ENUM_EXPOSURE_SCOPE
  {
   EXPOSURE_ALL_POSITIONS = 0,  // All positions on the account (incl. manual)
   EXPOSURE_SAME_MAGIC    = 1   // Only positions of this EA (same magic number)
  };

enum ENUM_LOT_MODE
  {
   LOT_FIXED        = 0,        // Fixed lot
   LOT_RISK_PERCENT = 1         // % of balance risked to EMA100 stop
  };

//--- inputs
input group "=== Box / activation ==="
input ENUM_TIMEFRAMES  InpTF               = PERIOD_CURRENT;       // Working timeframe
input int              InpLookback         = 100;                  // Candles in the box window
input int              InpATRPeriod        = 100;                  // ATR period
input double           InpATRMult          = 4.0;                  // Band half-width in ATRs
input double           InpMinInsidePct     = 90.0;                 // Min % of candles inside band
input ENUM_BOX_CENTER  InpBoxCenter        = BOX_CENTER_MEAN_CLOSE;// Box centre
input ENUM_INSIDE_MODE InpInsideMode       = INSIDE_BY_CLOSE;      // How "inside" is measured
input double           InpMaxNetMoveATR    = 0.5;               // "Price unchanged": max |close[1]-close[100]| in ATRs (0 = off)

input group "=== Entries ==="
input int              InpOppositeLockBars = 75;                   // Bars to block the opposite side after a trade
input int              InpMaxPerSide       = 1;                    // Max open positions per side
input int              InpMaxEntrySlipPts  = 15;                   // Max points price may be BEYOND the band at entry
input int              InpDeviationPts     = 10;                   // Max slippage sent with the order (points)
input int              InpMaxFillSlipPts   = 15;                   // Close at once if fill is this far from requested price (0 = off)

input group "=== Currency exposure ==="
input bool             InpCurrencyFilter   = true;                 // Block same-side exposure to a currency already held
input ENUM_EXPOSURE_SCOPE InpExposureScope = EXPOSURE_ALL_POSITIONS; // Which open positions count
input bool             InpExposureForexOnly = true;                // Only forex-type symbols count (indices/stocks/CFDs ignored)
input int              InpMinStopPts       = 0;                    // Min SL distance in points (0 = broker stops level only)

input group "=== Position size ==="
input ENUM_LOT_MODE    InpLotMode          = LOT_FIXED;            // Lot mode
input double           InpFixedLot         = 0.05;                 // Fixed lot
input double           InpRiskPercent      = 1.0;                  // Risk % (risk mode)

input group "=== Exits ==="
input int              InpEMASlowPeriod    = 100;                  // EMA for initial stop / TP distance
input int              InpEMAFastPeriod    = 50;                   // EMA for trailing stop after TP1
input ENUM_APPLIED_PRICE InpEMAPrice       = PRICE_CLOSE;          // Price used by both EMAs
input bool             InpTrailOnlyImprove = true;                 // Trailing stop only moves in profit direction
input bool             InpCloseIfEMACrossed= true;                 // Close remainder if price is already beyond EMA50

input group "=== Gap / spike / volatility protection ==="
input int              InpMaxSpreadPts     = 50;                   // Max spread (points)
input double           InpMaxGapATR        = 1.0;                  // Block if bar opens this many ATRs from prior close (0 = off)
input double           InpMaxTickJumpATR   = 0.5;                  // Block if one tick jumps this many ATRs (0 = off)
input double           InpMaxBarRangeATR   = 2.0;                  // Block if current candle range exceeds this many ATRs (0 = off)
input int              InpVolFastATR       = 14;                   // Fast ATR period for volatility ratio
input double           InpMaxVolRatio      = 2.0;                  // Block if fastATR / ATR(100) above this (0 = off)
input int              InpCooldownBars     = 3;                    // Bars to stay blocked after a gap / spike

input group "=== News filter (economic calendar, live only) ==="
input bool             InpUseNewsFilter    = true;                 // Use news filter
input int              InpNewsMinsBefore   = 30;                   // Minutes before event
input int              InpNewsMinsAfter    = 30;                   // Minutes after event
input ENUM_CALENDAR_EVENT_IMPORTANCE InpNewsMinImportance = CALENDAR_IMPORTANCE_HIGH; // Minimum importance
input string           InpNewsExtraCcy     = "";                   // Extra currencies, comma separated (e.g. USD,EUR)
input int              InpNewsRefreshSec   = 30;                   // How often the calendar is re-checked (seconds)

input group "=== General ==="
input ulong            InpMagic            = 20261217;             // Magic number
input bool             InpDrawBox          = true;                 // Draw box lines on chart

//--- globals
CTrade   g_trade;
int      g_hATR      = INVALID_HANDLE;
int      g_hATRFast  = INVALID_HANDLE;
int      g_hEmaSlow  = INVALID_HANDLE;
int      g_hEmaFast  = INVALID_HANDLE;

double   g_upper = 0, g_lower = 0, g_center = 0, g_atr = 0;
double   g_insidePct = 0, g_netMoveATR = 0;
bool     g_boxActive = false;
bool     g_armLong = false, g_armShort = false;
datetime g_lastBarTime = 0;
datetime g_blockUntil  = 0;
string   g_blockReason = "";
string   g_newsNote    = "";
double   g_lastBid     = 0;
string   g_prefix      = "";
string   g_newsCcy[];

//+------------------------------------------------------------------+
//| Helpers                                                          |
//+------------------------------------------------------------------+
int VolumeDigits()
  {
   double step = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_STEP);
   if(step <= 0) return 2;
   return (int)MathMax(0, MathCeil(-MathLog10(step) - 1e-9));
  }

double NormalizeVolumeDown(double v)
  {
   double step = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_STEP);
   double minV = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MIN);
   double maxV = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MAX);
   if(step <= 0) step = 0.01;
   v = MathFloor(v / step + 1e-7) * step;
   if(v < minV) return 0.0;
   if(v > maxV) v = maxV;
   return NormalizeDouble(v, VolumeDigits());
  }

//--- half of the position, rounded UP to the lot step.
//--- If the remainder would be smaller than the minimum lot, the full volume is returned.
//--- 0.01 -> 0.01 (all), 0.02 -> 0.01, 0.03 -> 0.02, 0.05 -> 0.03
double HalfVolumeRoundUp(double vol)
  {
   double step = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_STEP);
   double minV = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MIN);
   if(step <= 0) step = 0.01;
   double c = MathCeil((vol / 2.0) / step - 1e-7) * step;
   if(c < minV) c = minV;
   if(vol - c < minV - 1e-9) c = vol;
   return NormalizeDouble(c, VolumeDigits());
  }

double StopDistanceMin()
  {
   long stops  = SymbolInfoInteger(_Symbol, SYMBOL_TRADE_STOPS_LEVEL);
   long freeze = SymbolInfoInteger(_Symbol, SYMBOL_TRADE_FREEZE_LEVEL);
   return (double)MathMax(stops, freeze) * _Point;
  }

bool IsHedging()
  {
   return ((ENUM_ACCOUNT_MARGIN_MODE)AccountInfoInteger(ACCOUNT_MARGIN_MODE) == ACCOUNT_MARGIN_MODE_RETAIL_HEDGING);
  }

string KeyTP(ulong ticket)   { return g_prefix + IntegerToString((long)ticket) + "_tp1"; }
string KeyHalf(ulong ticket) { return g_prefix + IntegerToString((long)ticket) + "_half"; }
string KeyLast(bool isLong)  { return g_prefix + (isLong ? "lastLong" : "lastShort"); }

void DeleteKeys(ulong ticket)
  {
   GlobalVariableDel(KeyTP(ticket));
   GlobalVariableDel(KeyHalf(ticket));
  }

void Block(string reason, int bars)
  {
   datetime until = TimeCurrent() + (datetime)(MathMax(bars, 1) * PeriodSeconds(InpTF));
   if(until > g_blockUntil)
     {
      g_blockUntil  = until;
      g_blockReason = reason;
      PrintFormat("[BRK] Entries blocked until %s : %s", TimeToString(g_blockUntil), reason);
     }
  }

int CountPositions(ENUM_POSITION_TYPE type)
  {
   int n = 0;
   for(int i = PositionsTotal() - 1; i >= 0; i--)
     {
      ulong t = PositionGetTicket(i);
      if(t == 0) continue;
      if(PositionGetString(POSITION_SYMBOL) != _Symbol) continue;
      if(PositionGetInteger(POSITION_MAGIC) != (long)InpMagic) continue;
      if((ENUM_POSITION_TYPE)PositionGetInteger(POSITION_TYPE) == type) n++;
     }
   return n;
  }

//+------------------------------------------------------------------+
//| Init / deinit                                                    |
//+------------------------------------------------------------------+
int OnInit()
  {
   if(InpLookback < 10 || InpATRPeriod < 1 || InpATRMult <= 0 ||
      InpMinInsidePct <= 0 || InpMinInsidePct > 100 ||
      InpEMASlowPeriod < 1 || InpEMAFastPeriod < 1)
      return INIT_PARAMETERS_INCORRECT;

   g_prefix = "BRK_" + IntegerToString((long)InpMagic) + "_" + _Symbol + "_";

   g_hATR     = iATR(_Symbol, InpTF, InpATRPeriod);
   g_hATRFast = iATR(_Symbol, InpTF, MathMax(1, InpVolFastATR));
   g_hEmaSlow = iMA(_Symbol, InpTF, InpEMASlowPeriod, 0, MODE_EMA, InpEMAPrice);
   g_hEmaFast = iMA(_Symbol, InpTF, InpEMAFastPeriod, 0, MODE_EMA, InpEMAPrice);
   if(g_hATR == INVALID_HANDLE || g_hATRFast == INVALID_HANDLE ||
      g_hEmaSlow == INVALID_HANDLE || g_hEmaFast == INVALID_HANDLE)
     {
      Print("[BRK] Failed to create indicator handles");
      return INIT_FAILED;
     }

   g_trade.SetExpertMagicNumber(InpMagic);
   g_trade.SetDeviationInPoints(InpDeviationPts);
   g_trade.SetTypeFillingBySymbol(_Symbol);
   g_trade.SetMarginMode();

   //--- news currencies: base + profit + extras
   ArrayResize(g_newsCcy, 0);
   string base   = SymbolInfoString(_Symbol, SYMBOL_CURRENCY_BASE);
   string profit = SymbolInfoString(_Symbol, SYMBOL_CURRENCY_PROFIT);
   if(base != "")   { int n = ArraySize(g_newsCcy); ArrayResize(g_newsCcy, n + 1); g_newsCcy[n] = base; }
   if(profit != "" && profit != base) { int n = ArraySize(g_newsCcy); ArrayResize(g_newsCcy, n + 1); g_newsCcy[n] = profit; }
   if(InpNewsExtraCcy != "")
     {
      string parts[];
      int k = StringSplit(InpNewsExtraCcy, ',', parts);
      for(int i = 0; i < k; i++)
        {
         string c = parts[i];
         StringTrimLeft(c); StringTrimRight(c); StringToUpper(c);
         if(c == "") continue;
         int n = ArraySize(g_newsCcy); ArrayResize(g_newsCcy, n + 1); g_newsCcy[n] = c;
        }
     }

   g_lastBarTime = 0;   // force box calculation on first tick
   return INIT_SUCCEEDED;
  }

void OnDeinit(const int reason)
  {
   if(g_hATR     != INVALID_HANDLE) IndicatorRelease(g_hATR);
   if(g_hATRFast != INVALID_HANDLE) IndicatorRelease(g_hATRFast);
   if(g_hEmaSlow != INVALID_HANDLE) IndicatorRelease(g_hEmaSlow);
   if(g_hEmaFast != INVALID_HANDLE) IndicatorRelease(g_hEmaFast);
   ObjectDelete(0, "BRK_UPPER");
   ObjectDelete(0, "BRK_LOWER");
   ObjectDelete(0, "BRK_CENTER");
   Comment("");
  }

//+------------------------------------------------------------------+
//| Box calculation                                                  |
//+------------------------------------------------------------------+
bool ComputeBox()
  {
   g_boxActive = false;

   if(Bars(_Symbol, InpTF) < InpLookback + InpATRPeriod + 2) return false;

   double atr[];
   if(CopyBuffer(g_hATR, 0, 1, 1, atr) != 1) return false;
   g_atr = atr[0];
   if(g_atr <= 0) return false;

   MqlRates r[];
   ArraySetAsSeries(r, true);
   int n = CopyRates(_Symbol, InpTF, 1, InpLookback, r);   // closed bars 1..N
   if(n != InpLookback) return false;

   double sum = 0, hh = -DBL_MAX, ll = DBL_MAX;
   for(int i = 0; i < n; i++)
     {
      sum += r[i].close;
      if(r[i].high > hh) hh = r[i].high;
      if(r[i].low  < ll) ll = r[i].low;
     }
   g_center = (InpBoxCenter == BOX_CENTER_MEAN_CLOSE) ? sum / n : (hh + ll) / 2.0;

   double half = InpATRMult * g_atr;
   g_upper = NormalizeDouble(g_center + half, _Digits);
   g_lower = NormalizeDouble(g_center - half, _Digits);

   int inside = 0;
   for(int i = 0; i < n; i++)
     {
      bool in;
      if(InpInsideMode == INSIDE_BY_CLOSE)
         in = (r[i].close <= g_upper && r[i].close >= g_lower);
      else
         in = (r[i].high <= g_upper && r[i].low >= g_lower);
      if(in) inside++;
     }
   g_insidePct  = 100.0 * inside / n;
   g_netMoveATR = MathAbs(r[0].close - r[n - 1].close) / g_atr;

   bool flat   = (InpMaxNetMoveATR <= 0) || (g_netMoveATR <= InpMaxNetMoveATR);
   g_boxActive = (g_insidePct >= InpMinInsidePct) && flat;
   return true;
  }

void DrawBox()
  {
   if(!InpDrawBox) return;
   color cU = g_boxActive ? clrLimeGreen : clrDimGray;
   color cL = g_boxActive ? clrTomato    : clrDimGray;
   string names[3] = {"BRK_UPPER", "BRK_LOWER", "BRK_CENTER"};
   double prices[3];
   prices[0] = g_upper; prices[1] = g_lower; prices[2] = g_center;
   color  cols[3];
   cols[0] = cU; cols[1] = cL; cols[2] = clrSilver;
   for(int i = 0; i < 3; i++)
     {
      if(ObjectFind(0, names[i]) < 0)
         ObjectCreate(0, names[i], OBJ_HLINE, 0, 0, prices[i]);
      ObjectSetDouble(0, names[i], OBJPROP_PRICE, prices[i]);
      ObjectSetInteger(0, names[i], OBJPROP_COLOR, cols[i]);
      ObjectSetInteger(0, names[i], OBJPROP_STYLE, i == 2 ? STYLE_DOT : STYLE_SOLID);
      ObjectSetInteger(0, names[i], OBJPROP_SELECTABLE, false);
      ObjectSetInteger(0, names[i], OBJPROP_BACK, true);
     }
  }

//+------------------------------------------------------------------+
//| Protection                                                       |
//+------------------------------------------------------------------+
void CheckBarGap()
  {
   if(InpMaxGapATR <= 0 || g_atr <= 0) return;
   double o  = iOpen(_Symbol, InpTF, 0);
   double c1 = iClose(_Symbol, InpTF, 1);
   if(o <= 0 || c1 <= 0) return;
   double gap = MathAbs(o - c1);
   if(gap > InpMaxGapATR * g_atr)
      Block(StringFormat("bar gap %.1f ATR", gap / g_atr), InpCooldownBars);
  }

void CheckTickJump(double bid)
  {
   if(InpMaxTickJumpATR > 0 && g_atr > 0 && g_lastBid > 0)
     {
      double jump = MathAbs(bid - g_lastBid);
      if(jump > InpMaxTickJumpATR * g_atr)
         Block(StringFormat("tick spike %.2f ATR", jump / g_atr), InpCooldownBars);
     }
   g_lastBid = bid;
  }

bool NewsBlocked()
  {
   if(!InpUseNewsFilter) return false;
   if(MQLInfoInteger(MQL_TESTER) || MQLInfoInteger(MQL_OPTIMIZATION)) return false; // calendar not available in tester

   static datetime lastCheck = 0;
   static bool     lastRes   = false;
   datetime now = TimeTradeServer();
   if(now - lastCheck < InpNewsRefreshSec) return lastRes;
   lastCheck = now;
   lastRes   = false;
   g_newsNote = "";

   datetime from = now - InpNewsMinsAfter * 60;
   datetime to   = now + InpNewsMinsBefore * 60;

   for(int c = 0; c < ArraySize(g_newsCcy); c++)
     {
      MqlCalendarValue vals[];
      if(!CalendarValueHistory(vals, from, to, NULL, g_newsCcy[c])) continue;
      for(int j = 0; j < ArraySize(vals); j++)
        {
         MqlCalendarEvent ev;
         if(!CalendarEventById(vals[j].event_id, ev)) continue;
         if(ev.importance >= InpNewsMinImportance)
           {
            g_newsNote = g_newsCcy[c] + " " + ev.name + " @ " + TimeToString(vals[j].time, TIME_DATE | TIME_MINUTES);
            lastRes = true;
            return true;
           }
        }
     }
   return false;
  }

bool EntryBlocked(const MqlTick &tk, string &why)
  {
   if(!TerminalInfoInteger(TERMINAL_TRADE_ALLOWED) || !MQLInfoInteger(MQL_TRADE_ALLOWED))
     { why = "trading not allowed"; return true; }

   double spreadPts = (tk.ask - tk.bid) / _Point;
   if(InpMaxSpreadPts > 0 && spreadPts > InpMaxSpreadPts)
     { why = StringFormat("spread %.0f > %d", spreadPts, InpMaxSpreadPts); return true; }

   if(TimeCurrent() < g_blockUntil)
     { why = "cooldown: " + g_blockReason; return true; }

   if(InpMaxBarRangeATR > 0 && g_atr > 0)
     {
      double rng = iHigh(_Symbol, InpTF, 0) - iLow(_Symbol, InpTF, 0);
      if(rng > InpMaxBarRangeATR * g_atr)
        {
         Block(StringFormat("candle range %.1f ATR", rng / g_atr), InpCooldownBars);
         why = "large candle";
         return true;
        }
     }

   if(InpMaxVolRatio > 0 && g_atr > 0)
     {
      double fa[];
      if(CopyBuffer(g_hATRFast, 0, 0, 1, fa) == 1 && fa[0] / g_atr > InpMaxVolRatio)
        { why = StringFormat("volatility ratio %.2f", fa[0] / g_atr); return true; }
     }

   if(NewsBlocked())
     { why = "news: " + g_newsNote; return true; }

   return false;
  }

//--- currency legs of a trade: long EURUSD = +EUR, -USD ; short EURUSD = -EUR, +USD
//--- symbols whose base and profit currency are the same (many index / stock CFDs) have no legs
int CurrencyLegs(string sym, bool isLong, string &ccy[], int &sign[])
  {
   ArrayResize(ccy, 0);
   ArrayResize(sign, 0);
   if(InpExposureForexOnly)
     {
      ENUM_SYMBOL_CALC_MODE cm = (ENUM_SYMBOL_CALC_MODE)SymbolInfoInteger(sym, SYMBOL_TRADE_CALC_MODE);
      if(cm != SYMBOL_CALC_MODE_FOREX && cm != SYMBOL_CALC_MODE_FOREX_NO_LEVERAGE) return 0; // indices, stocks, CFDs ignored
     }
   string base   = SymbolInfoString(sym, SYMBOL_CURRENCY_BASE);
   string profit = SymbolInfoString(sym, SYMBOL_CURRENCY_PROFIT);
   if(base == "" || profit == "" || base == profit) return 0;
   ArrayResize(ccy, 2);
   ArrayResize(sign, 2);
   ccy[0] = base;   sign[0] = isLong ? 1 : -1;
   ccy[1] = profit; sign[1] = isLong ? -1 : 1;
   return 2;
  }

//--- true if the new trade would add exposure in the SAME direction to a currency
//--- that an open position already has (e.g. long EURUSD open -> long GBPUSD blocked, both short USD)
bool CurrencyConflict(bool isLong, string &why)
  {
   if(!InpCurrencyFilter) return false;

   string newCcy[]; int newSign[];
   if(CurrencyLegs(_Symbol, isLong, newCcy, newSign) == 0) return false;

   for(int i = PositionsTotal() - 1; i >= 0; i--)
     {
      ulong t = PositionGetTicket(i);
      if(t == 0) continue;
      if(InpExposureScope == EXPOSURE_SAME_MAGIC && PositionGetInteger(POSITION_MAGIC) != (long)InpMagic) continue;

      string psym  = PositionGetString(POSITION_SYMBOL);
      bool   pLong = ((ENUM_POSITION_TYPE)PositionGetInteger(POSITION_TYPE) == POSITION_TYPE_BUY);

      string pc[]; int ps[];
      int n = CurrencyLegs(psym, pLong, pc, ps);
      for(int a = 0; a < n; a++)
         for(int b = 0; b < ArraySize(newCcy); b++)
            if(pc[a] == newCcy[b] && ps[a] == newSign[b])
              {
               why = StringFormat("currency exposure: %s %s already open (%s %s)",
                                  pLong ? "long" : "short", psym,
                                  ps[a] > 0 ? "long" : "short", pc[a]);
               return true;
              }
     }
   return false;
  }

bool SideAllowed(bool isLong, string &why)
  {
   if(CurrencyConflict(isLong, why)) return false;

   ENUM_POSITION_TYPE same = isLong ? POSITION_TYPE_BUY : POSITION_TYPE_SELL;
   if(CountPositions(same) >= InpMaxPerSide)
     { why = "max positions on this side"; return false; }

   if(!IsHedging() && CountPositions(isLong ? POSITION_TYPE_SELL : POSITION_TYPE_BUY) > 0)
     { why = "netting account has opposite position"; return false; }

   string k = KeyLast(!isLong);   // last trade of the OPPOSITE side
   if(GlobalVariableCheck(k))
     {
      datetime t = (datetime)GlobalVariableGet(k);
      int shift = iBarShift(_Symbol, InpTF, t, false);
      if(shift >= 0 && shift < InpOppositeLockBars)
        {
         why = StringFormat("opposite-side lock (%d/%d bars)", shift, InpOppositeLockBars);
         return false;
        }
     }
   return true;
  }

//+------------------------------------------------------------------+
//| Lots                                                             |
//+------------------------------------------------------------------+
double CalcLots(ENUM_ORDER_TYPE type, double price, double sl)
  {
   double lots = InpFixedLot;
   if(InpLotMode == LOT_RISK_PERCENT)
     {
      double risk = AccountInfoDouble(ACCOUNT_BALANCE) * InpRiskPercent / 100.0;
      double pl = 0;
      if(!OrderCalcProfit(type, _Symbol, 1.0, price, sl, pl) || pl >= 0)
        { Print("[BRK] OrderCalcProfit failed"); return 0; }
      lots = risk / (-pl);
     }
   double v = NormalizeVolumeDown(lots);
   if(v <= 0)
      PrintFormat("[BRK] Calculated lot %.4f below broker minimum %.2f - trade skipped",
                  lots, SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MIN));
   return v;
  }

//+------------------------------------------------------------------+
//| Open trade                                                       |
//+------------------------------------------------------------------+
bool OpenTrade(bool isLong, double band)
  {
   MqlTick tk;
   if(!SymbolInfoTick(_Symbol, tk)) return false;

   double ema[];
   if(CopyBuffer(g_hEmaSlow, 0, 0, 1, ema) != 1) return false;

   double price = isLong ? tk.ask : tk.bid;
   double sl    = NormalizeDouble(ema[0], _Digits);
   double dist  = isLong ? price - sl : sl - price;
   double minD  = MathMax(StopDistanceMin(), InpMinStopPts * _Point);

   if(dist <= 0 || dist <= minD)
     {
      PrintFormat("[BRK] %s skipped: EMA%d stop %.5f invalid / too close to price %.5f",
                  isLong ? "BUY" : "SELL", InpEMASlowPeriod, sl, price);
      return false;
     }

   ENUM_ORDER_TYPE ot = isLong ? ORDER_TYPE_BUY : ORDER_TYPE_SELL;
   double lots = CalcLots(ot, price, sl);
   if(lots <= 0) return false;

   bool ok = isLong ? g_trade.Buy(lots, _Symbol, price, sl, 0, "BRK long")
                    : g_trade.Sell(lots, _Symbol, price, sl, 0, "BRK short");
   uint rc = g_trade.ResultRetcode();
   if(!ok || (rc != TRADE_RETCODE_DONE && rc != TRADE_RETCODE_DONE_PARTIAL && rc != TRADE_RETCODE_PLACED))
     {
      PrintFormat("[BRK] %s failed: %u %s", isLong ? "BUY" : "SELL", rc, g_trade.ResultRetcodeDescription());
      return false;
     }

   //--- locate position and check real fill
   double fill  = g_trade.ResultPrice();
   ulong  deal  = g_trade.ResultDeal();
   ulong  posId = 0;
   if(deal > 0 && HistoryDealSelect(deal))
     {
      posId = (ulong)HistoryDealGetInteger(deal, DEAL_POSITION_ID);
      if(fill <= 0) fill = HistoryDealGetDouble(deal, DEAL_PRICE);
     }

   if(posId > 0 && fill > 0 && InpMaxFillSlipPts > 0)
     {
      double slipPts = MathAbs(fill - price) / _Point;
      if(slipPts > InpMaxFillSlipPts)
        {
         PrintFormat("[BRK] Fill slippage %.0f pts > %d - closing position %I64u", slipPts, InpMaxFillSlipPts, posId);
         g_trade.PositionClose(posId);
         return false;
        }
     }

   //--- TP1 from the real fill price: same distance as fill -> EMA100 stop
   if(posId > 0 && fill > 0)
     {
      double d   = MathAbs(fill - sl);
      double tp1 = NormalizeDouble(isLong ? fill + d : fill - d, _Digits);
      GlobalVariableSet(KeyTP(posId), tp1);
     }

   //--- start opposite-side lock
   GlobalVariableSet(KeyLast(isLong), (double)iTime(_Symbol, InpTF, 0));

   PrintFormat("[BRK] %s %.2f @ %.5f (band %.5f) SL(EMA%d) %.5f",
               isLong ? "BUY" : "SELL", lots, fill, band, InpEMASlowPeriod, sl);
   return true;
  }

//+------------------------------------------------------------------+
//| Entry logic                                                      |
//+------------------------------------------------------------------+
void CheckEntries(const MqlTick &tk)
  {
   if(!g_boxActive) { g_armLong = false; g_armShort = false; return; }

   double bid = tk.bid;
   bool longTrig  = g_armLong  && bid >= g_upper;
   bool shortTrig = g_armShort && bid <= g_lower;

   if(longTrig)
     {
      g_armLong = false;   // one attempt per touch; re-arms when price is back inside
      string why = "";
      double over = (bid - g_upper) / _Point;
      if(over > InpMaxEntrySlipPts)
         PrintFormat("[BRK] BUY skipped: price %.0f pts beyond upper band (gap/spike)", over);
      else if(EntryBlocked(tk, why))
         Print("[BRK] BUY skipped: ", why);
      else if(!SideAllowed(true, why))
         Print("[BRK] BUY skipped: ", why);
      else
         OpenTrade(true, g_upper);
     }

   if(shortTrig)
     {
      g_armShort = false;
      string why = "";
      double over = (g_lower - bid) / _Point;
      if(over > InpMaxEntrySlipPts)
         PrintFormat("[BRK] SELL skipped: price %.0f pts beyond lower band (gap/spike)", over);
      else if(EntryBlocked(tk, why))
         Print("[BRK] SELL skipped: ", why);
      else if(!SideAllowed(false, why))
         Print("[BRK] SELL skipped: ", why);
      else
         OpenTrade(false, g_lower);
     }

   //--- arm a side only when price is back inside the band
   if(bid < g_upper) g_armLong  = true;
   if(bid > g_lower) g_armShort = true;
  }

//+------------------------------------------------------------------+
//| Position management                                              |
//+------------------------------------------------------------------+
bool ClosePartial(ulong ticket, ENUM_POSITION_TYPE type, double vol)
  {
   if(IsHedging())
      return g_trade.PositionClosePartial(ticket, vol);
   //--- netting: an opposite deal reduces the position, SL is kept
   return (type == POSITION_TYPE_BUY) ? g_trade.Sell(vol, _Symbol, 0, 0, 0, "BRK TP1")
                                      : g_trade.Buy(vol, _Symbol, 0, 0, 0, "BRK TP1");
  }

void TrailToEMA(ulong ticket, ENUM_POSITION_TYPE type, double curSL, double curTP,
                double ema, const MqlTick &tk)
  {
   double newSL = NormalizeDouble(ema, _Digits);
   double minD  = StopDistanceMin();

   if(type == POSITION_TYPE_BUY)
     {
      if(tk.bid <= newSL)
        {
         if(InpCloseIfEMACrossed && g_trade.PositionClose(ticket))
            PrintFormat("[BRK] Long %I64u closed: price below EMA%d", ticket, InpEMAFastPeriod);
         return;
        }
      if(tk.bid - newSL < minD) return;
      if(InpTrailOnlyImprove && curSL > 0 && newSL <= curSL + _Point / 2) return;
     }
   else
     {
      if(tk.ask >= newSL)
        {
         if(InpCloseIfEMACrossed && g_trade.PositionClose(ticket))
            PrintFormat("[BRK] Short %I64u closed: price above EMA%d", ticket, InpEMAFastPeriod);
         return;
        }
      if(newSL - tk.ask < minD) return;
      if(InpTrailOnlyImprove && curSL > 0 && newSL >= curSL - _Point / 2) return;
     }

   if(MathAbs(newSL - curSL) < _Point / 2) return;

   if(!g_trade.PositionModify(ticket, newSL, curTP))
      PrintFormat("[BRK] Trail modify failed %I64u: %u %s", ticket,
                  g_trade.ResultRetcode(), g_trade.ResultRetcodeDescription());
  }

void ManagePositions(const MqlTick &tk)
  {
   double emaFast[];
   bool haveFast = (CopyBuffer(g_hEmaFast, 0, 1, 1, emaFast) == 1);   // closed-bar EMA50: updates once per bar

   for(int i = PositionsTotal() - 1; i >= 0; i--)
     {
      ulong ticket = PositionGetTicket(i);
      if(ticket == 0) continue;
      if(PositionGetString(POSITION_SYMBOL) != _Symbol) continue;
      if(PositionGetInteger(POSITION_MAGIC) != (long)InpMagic) continue;

      ENUM_POSITION_TYPE type = (ENUM_POSITION_TYPE)PositionGetInteger(POSITION_TYPE);
      double open = PositionGetDouble(POSITION_PRICE_OPEN);
      double sl   = PositionGetDouble(POSITION_SL);
      double tp   = PositionGetDouble(POSITION_TP);
      double vol  = PositionGetDouble(POSITION_VOLUME);

      string kTP   = KeyTP(ticket);
      string kHalf = KeyHalf(ticket);

      //--- recover TP1 if it was not stored (e.g. EA restarted): distance open -> initial SL
      if(!GlobalVariableCheck(kTP) && !GlobalVariableCheck(kHalf))
        {
         if(sl <= 0) continue;
         double d = MathAbs(open - sl);
         GlobalVariableSet(kTP, NormalizeDouble(type == POSITION_TYPE_BUY ? open + d : open - d, _Digits));
        }

      bool halfDone = GlobalVariableCheck(kHalf);

      if(!halfDone)
        {
         double tp1 = GlobalVariableGet(kTP);
         bool hit = (type == POSITION_TYPE_BUY) ? (tk.bid >= tp1) : (tk.ask <= tp1);
         if(!hit) continue;

         double cv = HalfVolumeRoundUp(vol);
         if(cv >= vol - 1e-9)
           {
            if(g_trade.PositionClose(ticket))
              {
               PrintFormat("[BRK] TP1 hit, full close %.2f (volume not divisible) ticket %I64u", vol, ticket);
               DeleteKeys(ticket);
              }
            continue;
           }

         if(!ClosePartial(ticket, type, cv))
           {
            PrintFormat("[BRK] Partial close failed %I64u: %u %s", ticket,
                        g_trade.ResultRetcode(), g_trade.ResultRetcodeDescription());
            continue;
           }
         GlobalVariableSet(kHalf, 1.0);
         PrintFormat("[BRK] TP1 hit, closed %.2f of %.2f, trailing rest on EMA%d", cv, vol, InpEMAFastPeriod);

         if(!PositionSelectByTicket(ticket)) continue;   // refresh after partial
         sl = PositionGetDouble(POSITION_SL);
         tp = PositionGetDouble(POSITION_TP);
        }

      if(haveFast)
         TrailToEMA(ticket, type, sl, tp, emaFast[0], tk);
     }
  }

//--- remove stored data of positions that no longer exist
void CleanupGlobals()
  {
   int plen = StringLen(g_prefix);
   for(int i = GlobalVariablesTotal() - 1; i >= 0; i--)
     {
      string n = GlobalVariableName(i);
      if(StringFind(n, g_prefix) != 0) continue;
      string rest = StringSubstr(n, plen);
      if(StringFind(rest, "last") == 0) continue;          // side-lock timestamps
      int us = StringFind(rest, "_");
      if(us <= 0) continue;
      ulong t = (ulong)StringToInteger(StringSubstr(rest, 0, us));
      if(t > 0 && !PositionSelectByTicket(t))
         GlobalVariableDel(n);
     }
  }

//+------------------------------------------------------------------+
//| Status panel                                                     |
//+------------------------------------------------------------------+
void UpdateComment()
  {
   string lockL = "-", lockS = "-";
   if(GlobalVariableCheck(KeyLast(true)))
     {
      int s = iBarShift(_Symbol, InpTF, (datetime)GlobalVariableGet(KeyLast(true)), false);
      if(s >= 0 && s < InpOppositeLockBars) lockS = StringFormat("SELL locked %d bars", InpOppositeLockBars - s);
     }
   if(GlobalVariableCheck(KeyLast(false)))
     {
      int s = iBarShift(_Symbol, InpTF, (datetime)GlobalVariableGet(KeyLast(false)), false);
      if(s >= 0 && s < InpOppositeLockBars) lockL = StringFormat("BUY locked %d bars", InpOppositeLockBars - s);
     }

   string blk = (TimeCurrent() < g_blockUntil) ? ("BLOCKED: " + g_blockReason) : "ok";
   Comment(StringFormat(
      "Range Breakout EMA  |  magic %I64u\n"
      "Box: %s   inside %.1f%% (need %.1f%%)   net move %.2f ATR\n"
      "Upper %s   Centre %s   Lower %s   ATR(%d) %s\n"
      "Armed: long %s / short %s\n"
      "Locks: %s | %s\n"
      "Protection: %s %s",
      InpMagic,
      g_boxActive ? "ACTIVE" : "inactive", g_insidePct, InpMinInsidePct, g_netMoveATR,
      DoubleToString(g_upper, _Digits), DoubleToString(g_center, _Digits),
      DoubleToString(g_lower, _Digits), InpATRPeriod, DoubleToString(g_atr, _Digits),
      g_armLong ? "yes" : "no", g_armShort ? "yes" : "no",
      lockL, lockS,
      blk, g_newsNote == "" ? "" : ("| news: " + g_newsNote)));
  }

//+------------------------------------------------------------------+
//| Tick                                                             |
//+------------------------------------------------------------------+
void OnTick()
  {
   MqlTick tk;
   if(!SymbolInfoTick(_Symbol, tk)) return;

   datetime bar0 = iTime(_Symbol, InpTF, 0);
   if(bar0 == 0) return;

   if(bar0 != g_lastBarTime)
     {
      if(ComputeBox())
        {
         g_lastBarTime = bar0;
         CheckBarGap();
         CleanupGlobals();
         DrawBox();
        }
      // if ComputeBox failed (data not ready) it is retried on the next tick
     }

   CheckTickJump(tk.bid);
   ManagePositions(tk);
   if(g_lastBarTime == bar0)
      CheckEntries(tk);
   UpdateComment();
  }
//+------------------------------------------------------------------+
