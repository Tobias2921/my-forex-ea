//+------------------------------------------------------------------+
//|            EagleEyes_Breaker_Simple_WithHTF.mq5                  |
//|  Breaker-only EA with HTF structure filter, RR, prop-risk, demo  |
//|  Toggles: ShowDashboard, ShowBreakerBlocks                       |
//+------------------------------------------------------------------+
#property strict
#property version "1.00"
#include <Trade/Trade.mqh>
CTrade trade;

//-------------------- INPUTS --------------------
input double RiskPercent      = 0.50;            // % risk per trade
input double RR_Ratio        = 4.0;             // Risk-to-Reward (e.g. 4.0 = 1:4)
input int    MaxDailyLossPct = 5;               // % max daily loss (prop rule)
input int    MaxTotalLossPct = 10;              // % max total drawdown
input int    NewsBufferMin   = 30;              // minutes before/after news to block trading
input ENUM_TIMEFRAMES HTF_Timeframe = PERIOD_H1; // Higher timeframe for structure filter
input bool   RequireHTFAlign = true;            // require HTF alignment (HH/HL or LH/LL)
input bool   ShowDashboard   = true;            // toggle dashboard
input bool   ShowBreakerBlocks = true;          // toggle zone plotting
// (news feed integration is placeholder — enable later if you have a feed)

//-------------------- GLOBALS --------------------
double StartBalance = 0.0;
double DayStartEquity = 0.0;
string LastTradeText = "No trades yet";
datetime LastTradeTime = 0;

//-------------------- INITIALIZATION --------------------
int OnInit()
{
   StartBalance = AccountInfoDouble(ACCOUNT_BALANCE);
   DayStartEquity = AccountInfoDouble(ACCOUNT_EQUITY);
   ChartSetInteger(0, CHART_EVENT_KEYBOARD, true); // enable key events if needed later
   Print("EagleEyes Breaker EA (simple) initialized. HTF = ", EnumToString(HTF_Timeframe));
   return(INIT_SUCCEEDED);
}

//-------------------- MAIN TICK --------------------
void OnTick()
{
   // News placeholder - if you have a feed implement here
   if(IsHighImpactNewsNearby()) { if(ShowDashboard) DrawDashboard("Trading paused (news)"); return; }

   // Risk locks (prop firm)
   if(!CheckRiskLimits()) { if(ShowDashboard) DrawDashboard("Trading paused (risk locks)"); return; }

   // HTF trend
   int htfBias = DetectHTFStructure(); // 1=up, -1=down, 0=unclear
   if(RequireHTFAlign && htfBias == 0) { if(ShowDashboard) DrawDashboard("HTF unclear"); return; }

   // Draw zones if toggled
   if(ShowBreakerBlocks) DrawBreakerBlocksVisuals();

   // Detect breaker confirmed and trade
   int bias = DetectBreakerConfirmation(htfBias); // returns 1 buy, -1 sell, 0 none
   if(bias != 0)
   {
      // Calculate SL/TP and lot
      double entry = (bias==1) ? SymbolInfoDouble(_Symbol, SYMBOL_ASK) : SymbolInfoDouble(_Symbol, SYMBOL_BID);
      double sl = (bias==1) ? iLow(_Symbol, PERIOD_M15, 1) : iHigh(_Symbol, PERIOD_M15, 1); // previous low/high
      // safety: if sl equals zero or equals entry, fallback small distance
      if(sl==0 || MathAbs(entry - sl) < (10*_Point))
      {
         if(bias==1) sl = entry - (30*_Point); else sl = entry + (30*_Point);
      }
      // ensure SL is on correct side
      if(bias==1 && sl >= entry) sl = entry - (30*_Point);
      if(bias==-1 && sl <= entry) sl = entry + (30*_Point);

      double tp = (bias==1) ? entry + MathAbs(entry - sl)*RR_Ratio : entry - MathAbs(entry - sl)*RR_Ratio;
      double lots = CalculateLots(entry, sl, RiskPercent);

      // Basic spread guard
      if(CurrentSpreadPoints() > 50) { Print("Spread too high, skipping"); if(ShowDashboard) DrawDashboard("Spread high"); return; }

      // Place trade
      bool opened = false;
      if(bias==1) opened = trade.Buy(lots, _Symbol, 0, sl, tp, "EagleEyes_Breaker");
      else opened = trade.Sell(lots, _Symbol, 0, sl, tp, "EagleEyes_Breaker");

      if(opened)
      {
         LastTradeTime = TimeCurrent();
         LastTradeText = (bias==1 ? "BUY " : "SELL ") + DoubleToString(lots,2) + " SL:" + DoubleToString(sl,Digits) + " TP:" + DoubleToString(tp,Digits);
         Print("Trade opened: ", LastTradeText);
         CSVLog("OPEN", LastTradeText, entry, sl, tp, lots);
      }
      else
      {
         Print("Order send failed. Check journal/terminal.");
      }
   }

   if(ShowDashboard) DrawDashboard("");
}

//-------------------- HTF STRUCTURE (HH/HL or LH/LL) --------------------
int DetectHTFStructure()
{
   // Need at least two HTF bars; use shifts 1 and 2
   double high1 = iHigh(_Symbol, HTF_Timeframe, 1);
   double high2 = iHigh(_Symbol, HTF_Timeframe, 2);
   double low1  = iLow(_Symbol, HTF_Timeframe, 1);
   double low2  = iLow(_Symbol, HTF_Timeframe, 2);

   if(high1 == 0 || high2 == 0 || low1 == 0 || low2 == 0) return 0;

   if(high1 > high2 && low1 > low2) return 1;   // Bullish structure (HH/HL)
   if(high1 < high2 && low1 < low2) return -1;  // Bearish structure (LH/LL)
   return 0; // unclear
}

//-------------------- BREAKER CONFIRMATION (simple heuristic) --------------------
int DetectBreakerConfirmation(int htfBias)
{
   // We'll use M15 as execution TF (can adapt). The logic:
   // - Look for BOS: last fractal break (very simple)
   // - Then check current M15 candle is an engulf/retest => confirm breaker
   // - Respect HTF bias if required

   // simple engulf check between last two M15 candles
   double o1 = iOpen(_Symbol, PERIOD_M15, 1);
   double c1 = iClose(_Symbol, PERIOD_M15, 1);
   double o0 = iOpen(_Symbol, PERIOD_M15, 0);
   double c0 = iClose(_Symbol, PERIOD_M15, 0);

   // bullish confirmation
   if(c0 > o0 && c0 > c1)
   {
      if(!RequireHTFAlign || htfBias == 1 || htfBias == 0) return 1;
   }
   // bearish confirmation
   if(c0 < o0 && c0 < c1)
   {
      if(!RequireHTFAlign || htfBias == -1 || htfBias == 0) return -1;
   }
   return 0;
}

//-------------------- DRAWING / VISUALS --------------------
void DrawBreakerBlocksVisuals()
{
   // draw a rectangle around the previous M15 candle as simple visual "breaker"
   int idx = 1;
   datetime t1 = iTime(_Symbol, PERIOD_M15, idx);
   datetime t2 = iTime(_Symbol, PERIOD_M15, idx-1);
   double high = iHigh(_Symbol, PERIOD_M15, idx);
   double low  = iLow(_Symbol, PERIOD_M15, idx);
   string name = "EagleBB_"+IntegerToString((int)t1);

   // delete if exists then recreate to refresh
   if(ObjectFind(0, name) >= 0) ObjectDelete(0, name);
   if(!ShowBreakerBlocks) return;

   if(ObjectCreate(0, name, OBJ_RECTANGLE, 0, t1, high, t2, low))
   {
      ObjectSetInteger(0, name, OBJPROP_COLOR, clrDodgerBlue);
      ObjectSetInteger(0, name, OBJPROP_STYLE, STYLE_SOLID);
      ObjectSetInteger(0, name, OBJPROP_WIDTH, 1);
      ObjectSetInteger(0, name, OBJPROP_BACK, true);
   }
}

//-------------------- DASHBOARD --------------------
void DrawDashboard(string extra)
{
   string label = "EagleEyes_Dash";
   string txt = "🦅 Eagle Eyes Breaker EA\n";
   txt += "Balance: " + DoubleToString(AccountInfoDouble(ACCOUNT_BALANCE),2) + "  Equity: " + DoubleToString(AccountInfoDouble(ACCOUNT_EQUITY),2) + "\n";
   txt += "Risk/trade: " + DoubleToString(RiskPercent,2) + "%  RR:1:" + DoubleToString(RR_Ratio,1) + "\n";
   int htf = DetectHTFStructure();
   string htfS = (htf==1) ? "HTF: Bullish" : (htf==-1) ? "HTF: Bearish" : "HTF: Flat";
   txt += htfS + " (TF: " + EnumToString(HTF_Timeframe) + ")\n";
   txt += "Last: " + LastTradeText + "\n";
   if(StringLen(extra)>0) txt += extra + "\n";

   if(ObjectFind(0, label) == -1)
   {
      ObjectCreate(0, label, OBJ_LABEL, 0, 0, 0);
      ObjectSetInteger(0, label, OBJPROP_CORNER, CORNER_RIGHT_UPPER);
      ObjectSetInteger(0, label, OBJPROP_XDISTANCE, 12);
      ObjectSetInteger(0, label, OBJPROP_YDISTANCE, 12);
      ObjectSetInteger(0, label, OBJPROP_FONTSIZE, 11);
      ObjectSetInteger(0, label, OBJPROP_COLOR, clrWhite);
   }
   ObjectSetString(0, label, OBJPROP_TEXT, txt);

   // small eagle label top-left as branding (toggle remains controlled by ShowDashboard)
   string logo = "EagleEyes_Logo";
   if(ObjectFind(0, logo) == -1)
   {
      ObjectCreate(0, logo, OBJ_LABEL, 0, 0, 0);
      ObjectSetInteger(0, logo, OBJPROP_CORNER, CORNER_LEFT_UPPER);
      ObjectSetInteger(0, logo, OBJPROP_XDISTANCE, 10);
      ObjectSetInteger(0, logo, OBJPROP_YDISTANCE, 6);
      ObjectSetInteger(0, logo, OBJPROP_FONTSIZE, 12);
      ObjectSetInteger(0, logo, OBJPROP_COLOR, clrSilver);
   }
   ObjectSetString(0, logo, OBJPROP_TEXT, "🦅 Eagle Eyes");
}

//-------------------- UTILITIES --------------------
double CalculateLots(double entry, double sl_price, double riskPct)
{
   double balance = AccountInfoDouble(ACCOUNT_BALANCE);
   double riskMoney = balance * (riskPct/100.0);
   double slPoints = MathAbs(entry - sl_price) / _Point;
   if(slPoints < 1) slPoints = 1;
   double tickValue = SymbolInfoDouble(_Symbol, SYMBOL_TRADE_TICK_VALUE);
   if(tickValue <= 0) tickValue = 1.0;
   // crude lot calc: riskMoney / (slPoints * tickValue)
   double lots = riskMoney / (slPoints * tickValue);
   double step = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_STEP);
   if(step <= 0) step = 0.01;
   double minLot = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MIN);
   if(minLot <= 0) minLot = 0.01;
   // quantize to step
   lots = MathFloor(lots / step) * step;
   if(lots < minLot) lots = minLot;
   double maxLot = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MAX);
   if(maxLot > 0 && lots > maxLot) lots = maxLot;
   return NormalizeDouble(lots, 2);
}

double CurrentSpreadPoints()
{
   MqlTick tick;
   if(!SymbolInfoTick(_Symbol, tick)) return DBL_MAX;
   return (tick.ask - tick.bid) / _Point;
}

//-------------------- NEWS & RISK PLACEHOLDERS --------------------
bool IsHighImpactNewsNearby()
{
   // Placeholder: return false by default.
   // Replace with real calendar feed logic if you want.
   return(false);
}

bool CheckRiskLimits()
{
   // daily & overall drawdown checks against starting balances
   double equity = AccountInfoDouble(ACCOUNT_EQUITY);
   double dailyDropPct = (DayStartEquity - equity) / DayStartEquity * 100.0;
   double overallDropPct = (StartBalance - equity) / StartBalance * 100.0;

   if(dailyDropPct >= MaxDailyLossPct) { Print("Daily loss limit reached: ", DoubleToString(dailyDropPct,2), "%"); return false; }
   if(overallDropPct >= MaxTotalLossPct) { Print("Overall drawdown limit reached: ", DoubleToString(overallDropPct,2), "%"); return false; }
   return true;
}

//-------------------- LOGGING --------------------
void CSVLog(string action, string note, double entry, double sl, double tp, double lots)
{
   string file = "EagleEyes_Log.csv";
   int h = FileOpen(file, FILE_READ|FILE_WRITE|FILE_CSV|FILE_ANSI, ';');
   if(h == INVALID_HANDLE)
   {
      h = FileOpen(file, FILE_WRITE|FILE_CSV|FILE_ANSI, ';');
      if(h == INVALID_HANDLE) return;
      FileWrite(h, "Time","Symbol","Action","Note","Entry","SL","TP","Lots","Equity");
   }
   FileSeek(h, 0, SEEK_END);
   FileWrite(h, TimeToString(TimeCurrent(), TIME_DATE|TIME_SECONDS), _Symbol, action, note, DoubleToString(entry,Digits), DoubleToString(sl,Digits), DoubleToString(tp,Digits), DoubleToString(lots,2), DoubleToString(AccountInfoDouble(ACCOUNT_EQUITY),2));
   FileClose(h);
}
