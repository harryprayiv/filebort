-- | The format strings that name a movie folder, a movie file and a TV
-- episode, and the cleaning that every rendered name goes through.
--
-- Ported from uniDork's Rename namespace (snapshots/namespace.u at
-- commit c01b815, 2026-09-09): parseFormat, parseSegment, sanitize,
-- collapseSpaces, shrink, tighten. The rules are uniDork's to the
-- letter, because the library on the NAS is named by them and a file
-- named here has to land beside the ones uniDork named.
--
-- A format is literal text with tokens in braces: "{ny} [{vf}]". What a
-- token stands for is decided by whoever renders (Filebort.Naming).
module Filebort.Format
  ( Part (..)
  , parseFormat
  , render
  , sanitize
  , tighten
  , collapseSpaces
  ) where

import Data.Text (Text)
import Data.Text qualified as T

data Part
  = Literal !Text
  | Token !Text
  deriving stock (Eq, Show)

-- | A "{" with no "}" after it is kept as it was written.
parseFormat :: Text -> [Part]
parseFormat template = case T.splitOn "{" template of
  [] -> []
  [ single ] -> [ Literal single | not (T.null single) ]
  first : rest -> [ Literal first | not (T.null first) ] <> concatMap segment rest
  where
    segment seg = case T.breakOn "}" seg of
      (_, "") -> [ Literal ("{" <> seg) ]
      (name, after) -> Token name : [ Literal (T.drop 1 after) | T.length after > 1 ]

-- | A format with every token looked up, then tightened.
render :: (Text -> Text) -> [Part] -> Text
render token parts = tighten (T.concat (map one parts))
  where
    one (Literal t) = t
    one (Token name) = token name

-- | Runs of spaces to one space. Only the space character counts, as
-- in uniDork.
collapseSpaces :: Text -> Text
collapseSpaces = T.intercalate " " . filter (not . T.null) . T.splitOn " "

-- | A title made safe for a file name: quotes dropped, every other
-- mark turned to a space, spaces collapsed.
sanitize :: Text -> Text
sanitize t = T.strip (collapseSpaces spaced)
  where
    dropped = T.filter (`notElem` ("'\"`" :: String)) t
    spaced = T.map (\c -> if c `elem` marks then ' ' else c) dropped
    marks = ":;,./\\?*<>|!@#$%^&+=~()[]{}\8212\8211\n\t\r" :: String

-- | What every rendered name goes through.
tighten :: Text -> Text
tighten =
  T.strip
    . T.replace " _" " "
    . T.replace "_ " " "
    . T.replace "[_" "["
    . T.replace "_]" "]"
    . shrink
    . collapseSpaces
  where
    -- uniDork replaces "__" with "_" five times over.
    shrink = foldr (.) id (replicate 5 (T.replace "__" "_"))
