class TechnicalAnalyzer:

    def __init__(self, df):
        self.df = df

    def analyze(self):
        """En son satırdaki veriyi alıp tahmin dili içermeyen nesnel Türkçe özet üretir."""
        son_kapanis = self.df["Close"].iloc[-1]
        son_sma = self.df["SMA_50"].iloc[-1]
        son_rsi = self.df["RSI"].iloc[-1]

        yorumlar = []

        # 1. 50 Günlük Ortalama Konumu (Yalnızca mevcut durum tespiti)
        if son_kapanis > son_sma:
            fark_yuzde = ((son_kapanis / son_sma) - 1) * 100 if son_sma else 0.0
            yorumlar.append(
                f"Fiyat ({son_kapanis:.2f}), 50 günlük hareketli ortalamanın ({son_sma:.2f}) %{fark_yuzde:.2f} üzerinde seyrediyor."
            )
        elif son_kapanis < son_sma:
            fark_yuzde = (1 - (son_kapanis / son_sma)) * 100 if son_sma else 0.0
            yorumlar.append(
                f"Fiyat ({son_kapanis:.2f}), 50 günlük hareketli ortalamanın ({son_sma:.2f}) %{fark_yuzde:.2f} altında seyrediyor."
            )
        else:
            yorumlar.append(
                f"Fiyat ({son_kapanis:.2f}), 50 günlük hareketli ortalama ({son_sma:.2f}) seviyesinde seyrediyor."
            )

        # 2. RSI Durumu (Tahmin ve al/sat yönlendirmesi olmadan)
        if son_rsi >= 70:
            yorumlar.append(
                f"RSI değeri {son_rsi:.2f} ile 70 eşiğinin üzerinde; son 14 günlük dönemde yükseliş hareketleri belirgin şekilde baskın."
            )
        elif son_rsi <= 30:
            yorumlar.append(
                f"RSI değeri {son_rsi:.2f} ile 30 eşiğinin altında; son 14 günlük dönemde düşüş hareketleri belirgin şekilde baskın."
            )
        else:
            yorumlar.append(
                f"RSI değeri {son_rsi:.2f} ile 30-70 aralığında; son 14 günlük dönemde yükseliş ve düşüş hareketleri görece dengeli."
            )

        return "\n".join(yorumlar)
