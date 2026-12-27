-- | Reading the XML of an NFO.
--
-- A reader for the XML Kodi's NFOs are written in: elements,
-- attributes in either kind of quote, text, the five named entities
-- and numbered ones, comments, CDATA, and the declaration and doctype
-- at the top, which are passed over. It checks that every element is
-- closed by its own name, and gives nothing for a document that is not
-- well formed, which is what uniDork's XML library did with the scene
-- NFOs that are ASCII art.
--
-- uniDork read NFOs through @unison/xml's Soup: Soup.named,
-- Soup.findFirst, Soup.attribute, Soup.texts. The four functions here
-- stand for those.
module Filebort.Xml
  ( Node (..)
  , parse
  , named
  , findFirst
  , attribute
  , allText
  ) where

import Data.Char (chr, isSpace)
import Data.Maybe (listToMaybe)
import Data.Text (Text)
import Data.Text qualified as T
import Data.Text.Read qualified as R

data Node
  = Element !Text ![(Text, Text)] ![Node]
  | Text' !Text
  deriving stock (Eq, Show)

-- | The document's root element.
parse :: Text -> Maybe Node
parse doc = case nodes (T.dropWhile isSpace (T.dropWhile (== '\65279') doc)) of
  Just (found, rest) | T.all isSpace rest -> case [ e | e@(Element {}) <- found ] of
    [ root ] -> Just root
    _ -> Nothing
  _ -> Nothing

-- | Nodes up to a closing tag or the end.
nodes :: Text -> Maybe ([Node], Text)
nodes input
  | T.null input = Just ([], input)
  | "</" `T.isPrefixOf` input = Just ([], input)
  | "<!--" `T.isPrefixOf` input = case T.breakOn "-->" input of
      (_, "") -> Nothing
      (_, rest) -> nodes (T.drop 3 rest)
  | "<![CDATA[" `T.isPrefixOf` input = case T.breakOn "]]>" (T.drop 9 input) of
      (_, "") -> Nothing
      (body, rest) -> prepend (Text' body) (T.drop 3 rest)
  | "<?" `T.isPrefixOf` input = case T.breakOn "?>" input of
      (_, "") -> Nothing
      (_, rest) -> nodes (T.drop 2 rest)
  | "<!" `T.isPrefixOf` input = case T.breakOn ">" input of
      (_, "") -> Nothing
      (_, rest) -> nodes (T.drop 1 rest)
  | "<" `T.isPrefixOf` input = do
      (e, rest) <- element (T.drop 1 input)
      prepend e rest
  | otherwise =
      let (body, rest) = T.breakOn "<" input
       in prepend (Text' (unescape body)) rest
  where
    prepend n rest = (\(more, left) -> (n : more, left)) <$> nodes rest

-- | An element, from just after its "<".
element :: Text -> Maybe (Node, Text)
element input = do
  let (name, afterName) = T.span (\c -> not (isSpace c) && c /= '>' && c /= '/') input
  if T.null name then Nothing else Just ()
  (attrs, afterAttrs) <- attributes (T.dropWhile isSpace afterName)
  case () of
    _
      | Just rest <- T.stripPrefix "/>" afterAttrs -> Just (Element name attrs [], rest)
      | Just rest <- T.stripPrefix ">" afterAttrs -> do
          (children, afterChildren) <- nodes rest
          closing <- T.stripPrefix ("</" <> name) afterChildren
          after <- T.stripPrefix ">" (T.dropWhile isSpace closing)
          Just (Element name attrs children, after)
      | otherwise -> Nothing

attributes :: Text -> Maybe ([(Text, Text)], Text)
attributes input
  | T.null input = Nothing
  | T.head input == '>' || T.head input == '/' = Just ([], input)
  | otherwise = do
      let (name, rest) = T.span (\c -> not (isSpace c) && c /= '=' && c /= '>' && c /= '/') input
      afterEq <- T.stripPrefix "=" (T.dropWhile isSpace rest)
      (quote, body) <- T.uncons (T.dropWhile isSpace afterEq)
      if quote == '"' || quote == '\'' then Just () else Nothing
      let (value, afterValue) = T.break (== quote) body
      if T.null afterValue || T.null name then Nothing else Just ()
      (more, left) <- attributes (T.dropWhile isSpace (T.drop 1 afterValue))
      Just ((name, unescape value) : more, left)

unescape :: Text -> Text
unescape t = case T.breakOn "&" t of
  (before, "") -> before
  (before, rest) -> case T.breakOn ";" rest of
    (_, "") -> before <> rest
    (entity, after) -> before <> known (T.drop 1 entity) <> unescape (T.drop 1 after)
  where
    known = \case
      "amp" -> "&"
      "lt" -> "<"
      "gt" -> ">"
      "quot" -> "\""
      "apos" -> "'"
      e
        | Just hex <- T.stripPrefix "#x" e, Right (n, "") <- R.hexadecimal hex, n < 0x110000 -> T.singleton (chr n)
        | Just dec <- T.stripPrefix "#" e, Right (n, "") <- R.decimal dec, n < 0x110000 -> T.singleton (chr n)
        | otherwise -> "&" <> e <> ";"

-- | Every element of that name at or below a node, in document order.
named :: Text -> Node -> [Node]
named name n = case n of
  Element here _ children -> [ n | here == name ] <> concatMap (named name) children
  Text' _ -> []

findFirst :: Text -> Node -> Maybe Node
findFirst name = listToMaybe . named name

attribute :: Text -> Node -> Maybe Text
attribute name = \case
  Element _ attrs _ -> lookup name attrs
  Text' _ -> Nothing

-- | All the text at or below a node.
allText :: Node -> Text
allText = \case
  Element _ _ children -> T.concat (map allText children)
  Text' t -> t
