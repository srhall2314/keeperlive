// Adapted from Yogurt (https://github.com/FrigadeHQ/yogurt), Copyright (c) 2026 Frigade, MIT License: licenses/Yogurt-MIT.txt
// Its app/test/hallucination.test.ts, less what is about a prompt.
import Testing
@testable import KeeperCore

@Suite struct MadeUpTests {
  @Test func stockLinesForSilence() {
    for t in ["Thank you.", "Thanks for watching!", "you", "Bye.", "Thank you for watching.", "Thank you very much.", "Bye!",
              "Gracias.", "¡Muchas gracias!", "Gracias por ver el video.", "Gracias por ver el vídeo.", "Subtítulos realizados por la comunidad de Amara.org", "¡Suscríbete al canal!"] {
      #expect(MadeUp.isSilenceGuess(t), "\(t)")
    }
    for t in ["Thank you for the update on the budget.", "You said Tuesday.", "Bye for now, see you Monday.",
              "Gracias por la actualización del presupuesto.", "Gracias, nos vemos el lunes.", "Sí, gracias por ver el video que mandé."] {
      #expect(!MadeUp.isSilenceGuess(t), "\(t)")
    }
  }
  @Test func subtitleCredits() {
    for t in ["Редактор субтитров А.Семкин Корректор А.Егорова", "Редактор субтитров М.Лосева Корректор А.Егорова", "Корректор А.Кулакова",
              "Субтитры сделал DimaTorzok", "Субтитры создавал DimaTorzok", "Субтитры подготовил И.Петров",
              "Untertitel im Auftrag des ZDF für funk, 2017", "Untertitelung des ZDF, 2020", "Untertitel von Stephanie Geiges",
              "Sous-titrage ST' 501", "Sous-titres réalisés par Jean Dupont", "Subtitles by Jane Doe", "Captions by Rev.com",
              "Sottotitoli creati dalla comunità Amara.org", "Subtítulos realizados por la comunidad de Amara.org", "Legendas pela comunidade Amara.org",
              "Napisy wykonane przez Jana Kowalskiego", "Ondertiteling door Jan de Vries", "字幕由Amara.org社区提供"] {
      #expect(MadeUp.isSubtitleCredit(t), "\(t)")
    }
    for t in ["Нам нужен корректор для этого текста к пятнице.", "Редактор сказал, что всё готово.", "Субтитры к видео будут завтра?",
              "Who made the subtitles for the launch video?", "The subtitles by default are off, can you turn them on?",
              "Die Untertitel fehlen noch im Export.", "Les sous-titres sont en retard, on les livre lundi.",
              "Subtitles by Jane Doe were great, but the client wants a second pass on the Spanish version before Friday please"] {
      #expect(!MadeUp.isSubtitleCredit(t), "\(t)")
    }
  }
  @Test func noiseTags() {
    for t in ["[music]", "(applause)", "♪", "*laughs*", "..."] { #expect(MadeUp.isNoiseTag(t), "\(t)") }
    for t in ["Okay.", "(laughs) yes, I agree"] { #expect(!MadeUp.isNoiseTag(t), "\(t)") }
  }
}
