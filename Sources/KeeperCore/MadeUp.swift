// Adapted from Yogurt (https://github.com/FrigadeHQ/yogurt), Copyright (c) 2026 Frigade, MIT License: licenses/Yogurt-MIT.txt
// Its app/src/main/asr/hallucination.ts and echo.ts (tokens), less what is about a prompt: this model gets none.
import Foundation

/// Lines a speech model makes up when there is no speech to read.
enum MadeUp {
  /// a text's words, in lower case; Chinese and Japanese by the character
  static func tokens(_ text: String) -> [String] {
    text.lowercased().matches(of: #/[\p{L}\p{N}]+/#).flatMap { m -> [String] in
      let w = String(m.output)
      return w.contains(#/[\p{Script=Han}\p{Script=Hiragana}\p{Script=Katakana}]/#) ? w.map(String.init) : [w]
    }
  }

  private static let guesses: Set<String> = Set([
    "you", "thank you", "thank you very much", "thanks", "thanks for watching", "thank you for watching", "thanks for watching bye",
    "thank you bye", "bye", "bye bye", "please subscribe", "like and subscribe", "for more information visit www fema org",
    "subtitles by the amara org community", "untertitel der amara org community", "sous titres réalisés para la communauté d amara org",
    "sous titres réalisés par la communauté d amara org", "ご視聴ありがとうございました", "продолжение следует",
    "gracias", "muchas gracias", "gracias por ver el video", "gracias por ver el vídeo", "gracias por ver", "suscríbete", "suscríbete al canal",
    "subtítulos realizados por la comunidad de amara org",
  ].map { tokens($0).joined(separator: " ") })

  /// One of the stock lines for silence. Only dropped where the audio was not clearly speech: people do say thank you.
  static func isSilenceGuess(_ text: String) -> Bool { guesses.contains(tokens(text).joined(separator: " ")) }

  /// The credit line at the end of a subtitled video. Never something said in a meeting, so it goes whatever the audio
  /// was: the line must start with the credit and stay short, so a sentence about subtitles stays.
  private static let credits: [NSRegularExpression] = [
    #"(?i)^редактор субтитров(?!\p{L})"#, #"(?i)^субтитры (?:сделал|создавал|подготовил|делал|выполнил|создал)\p{L}*"#, #"^[Кк]орректор\s+\p{Lu}\.\s?\p{Lu}"#,
    #"(?i)^(?:subtitles|subtitled|captions|captioned|captioning) by(?!\p{L})"#, #"(?i)^untertitel(?:ung)?\s+(?:im auftrag|des|der|von)(?!\p{L})"#,
    #"(?i)^sous[- ]titr(?:age|es?)(?!\p{L})(?!\s+(?:sont|est|en|du|de la|pour)(?!\p{L}))"#, #"(?i)^sottotitoli (?:creati|a cura|di|e revisione)(?!\p{L})"#,
    #"(?i)^subtítulos (?:realizados|por|hechos|creados)(?!\p{L})"#, #"(?i)^legendas (?:pela|por|feitas)(?!\p{L})"#, #"(?i)^napisy (?:wykonane|stworzone|przygotowa)"#,
    #"(?i)^ondertiteling (?:door|van)(?!\p{L})"#, #"^字幕(?:由|提供|制作|製作)"#,
  ].map { try! NSRegularExpression(pattern: $0) }
  static let creditMaxChars = 80
  static func isSubtitleCredit(_ text: String) -> Bool {
    let t = text.precomposedStringWithCompatibilityMapping.trimmingCharacters(in: .whitespacesAndNewlines)
    let all = NSRange(t.startIndex..., in: t)
    return t.count <= creditMaxChars && credits.contains { $0.firstMatch(in: t, range: all) != nil }
  }

  /// noise tags: "[music]", "(applause)", "♪"
  private static let noise = try! NSRegularExpression(pattern: #"^[\[(♪*].*[\])♪*]$|^[♪\s.]+$"#)
  static func isNoiseTag(_ text: String) -> Bool { noise.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil }
}
