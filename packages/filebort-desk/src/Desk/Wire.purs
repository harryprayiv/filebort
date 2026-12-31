-- | The lines both desks and the catalog's api speak: PostgreSQL's COPY
-- | text format. A row is a line, fields are between tabs, an absent
-- | value is \N, and a tab, a newline, a return or a backslash inside a
-- | value is written with a backslash before it.
module Desk.Wire
  ( Rows
  , parse
  , render
  , cell
  , whole
  ) where

import Prelude

import Data.Array (filter, foldl, index, snoc)
import Data.Int as Int
import Data.Maybe (Maybe(..), fromMaybe)
import Data.String (Pattern(..), Replacement(..), contains, joinWith, replaceAll, split)
import Data.String.CodeUnits (fromCharArray, toCharArray)

type Rows = Array (Array (Maybe String))

parse :: String -> Rows
parse body = map line (filter (_ /= "") (split (Pattern "\n") body))
  where
  line = map field <<< split (Pattern "\t")
  field "\\N" = Nothing
  field text = Just (unescape text)

unescape :: String -> String
unescape text
  | not (contains (Pattern "\\") text) = text
  | otherwise = fromCharArray (foldl step { out: [], escaped: false } (toCharArray text)).out
      where
      step acc c
        | acc.escaped = { out: snoc acc.out (meant c), escaped: false }
        | c == '\\' = acc { escaped = true }
        | otherwise = acc { out = snoc acc.out c }
      meant 't' = '\t'
      meant 'n' = '\n'
      meant 'r' = '\r'
      meant c = c

render :: Rows -> String
render rows = joinWith "" (map (\r -> joinWith "\t" (map field r) <> "\n") rows)
  where
  field Nothing = "\\N"
  field (Just text) =
    replaceAll (Pattern "\r") (Replacement "\\r")
      ( replaceAll (Pattern "\n") (Replacement "\\n")
          ( replaceAll (Pattern "\t") (Replacement "\\t")
              (replaceAll (Pattern "\\") (Replacement "\\\\") text)
          )
      )

-- | A field of a row as text; nothing for an absent value or a short row.
cell :: Int -> Array (Maybe String) -> String
cell i row = fromMaybe "" (join (index row i))

-- | A field of a row as a whole number; nought when it is not one.
whole :: Int -> Array (Maybe String) -> Int
whole i row = fromMaybe 0 (Int.fromString (cell i row))
