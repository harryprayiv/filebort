module ReportSpec (spec) where

import Data.ByteString.Char8 qualified as B
import Nixtune.Catalog.Report
import System.Directory (doesFileExist, getTemporaryDirectory, removeFile)
import System.Posix.Process (getProcessID)
import Test.Hspec

report :: Report
report =
  Report
    { files = [ ("probed", 70123), ("found", 412), ("gone", 3) ]
    , sound = [ ("analysed", 1200), ("waiting", 68000) ]
    , wanted = [ ("arrived", 2) ]
    , checked = [ ("verified", 61000), ("suspect", 3100) ]
    , work = [ ("sounds", 80696), ("levels_measured", 4200) ]
    , recent = [ ("Alice Coltrane/Journey in Satchidananda", 1796144000), ("Sun Ra/Lanquidity", 1796100000) ]
    , pace = 5
    , lastPass = Just 1796140800
    , written = 1796144400
    }

spec :: Spec
spec = describe "the status file" $ do
  let ls = B.lines (render report)
      value name = [ B.drop (B.length name + 1) l | l <- ls, (name <> " ") `B.isPrefixOf` l ]
  it "has every stage and every state, with 0 for one that has no rows" $ do
    map (\s -> value ("nixtune_catalog_files{stage=\"" <> s <> "\"}")) stages `shouldBe` [ [ "412" ], [ "70123" ], [ "0" ], [ "3" ] ]
    map (\s -> value ("nixtune_catalog_sound{state=\"" <> s <> "\"}")) sounds `shouldBe` [ [ "68000" ], [ "1200" ], [ "0" ], [ "0" ] ]
    map (\s -> value ("nixtune_catalog_wanted{state=\"" <> s <> "\"}")) wants `shouldBe` [ [ "0" ], [ "0" ], [ "2" ], [ "0" ] ]
    map (\s -> value ("nixtune_catalog_verdict{verdict=\"" <> s <> "\"}")) [ "verified", "plausible", "suspect", "unchecked", "untagged" ] `shouldBe` [ [ "61000" ], [ "0" ], [ "3100" ], [ "0" ], [ "0" ] ]
  it "says how far each slower job has got, with 0 for one that has not begun" $ do
    value "nixtune_catalog_work{what=\"sounds\"}" `shouldBe` [ "80696" ]
    value "nixtune_catalog_work{what=\"levels_measured\"}" `shouldBe` [ "4200" ]
    value "nixtune_catalog_work{what=\"new_held\"}" `shouldBe` [ "0" ]
    length [ () | l <- ls, "nixtune_catalog_work{" `B.isPrefixOf` l ] `shouldBe` length jobs
  it "says the pace, the last whole pass and when it was written" $ do
    value "nixtune_catalog_pace_percent" `shouldBe` [ "5" ]
    value "nixtune_catalog_last_pass_timestamp_seconds" `shouldBe` [ "1796140800" ]
    value "nixtune_catalog_written_timestamp_seconds" `shouldBe` [ "1796144400" ]
  it "says 0 for the last pass when none has finished" $
    [ l | l <- B.lines (render report { lastPass = Nothing }), "nixtune_catalog_last_pass_timestamp_seconds " `B.isPrefixOf` l ] `shouldBe` [ "nixtune_catalog_last_pass_timestamp_seconds 0" ]
  it "is lines Prometheus reads: a comment, or a name, perhaps a label, and a whole number" $ do
    let ok l = "# HELP " `B.isPrefixOf` l || "# TYPE " `B.isPrefixOf` l || sample l
        -- A label's value may hold spaces, so the number is what
        -- follows the last one.
        sample l =
          let (front, n) = B.breakEnd (== ' ') l
           in "nixtune_catalog_" `B.isPrefixOf` front && B.length front > 1 && not (B.null n) && B.all (`elem` ['0' .. '9']) n
    filter (not . ok) ls `shouldBe` []
  it "names the new music last put into the library, newest first, with when" $
    [ l | l <- ls, "nixtune_catalog_recent{" `B.isPrefixOf` l ]
      `shouldBe` [ "nixtune_catalog_recent{title=\"Alice Coltrane/Journey in Satchidananda\"} 1796144000"
                 , "nixtune_catalog_recent{title=\"Sun Ra/Lanquidity\"} 1796100000"
                 ]
  it "names nothing where nothing has been put away, and still says what the series is" $ do
    let none = B.lines (render report { recent = [] })
    [ l | l <- none, "nixtune_catalog_recent{" `B.isPrefixOf` l ] `shouldBe` []
    [ l | l <- none, "# TYPE nixtune_catalog_recent " `B.isPrefixOf` l ] `shouldBe` [ "# TYPE nixtune_catalog_recent gauge" ]
  it "writes a name once, at its newest time, so the collector does not refuse the file" $
    recentLines "x{" [ ("a", 30), ("b", 20), ("a", 10) ] `shouldBe` [ "x{title=\"a\"} 30", "x{title=\"b\"} 20" ]
  it "leaves out a name that is empty and writes no more than recentKept" $ do
    recentLines "x{" [ ("", 5), ("a", 4) ] `shouldBe` [ "x{title=\"a\"} 4" ]
    length (recentLines "x{" [ (B.pack (show n), n) | n <- [ 1 .. 50 ] ]) `shouldBe` recentKept
  it "writes a backslash, a quote and a line feed in a name the way the text format says" $ do
    label "AC\\DC \"Live\"" `shouldBe` "AC\\\\DC \\\"Live\\\""
    label "two\nlines" `shouldBe` "two\\nlines"
    label "tab\there" `shouldBe` "tab here"
  it "puts the labels that come before the title in front of it" $
    recentLines "filebort_video_recent{kind=\"movie\"," [ ("Heat (1995)", 7) ] `shouldBe` [ "filebort_video_recent{kind=\"movie\",title=\"Heat (1995)\"} 7" ]
  it "never reports a count below nothing" $
    [ l | l <- B.lines (render report { files = [ ("found", -4) ] }), "{stage=\"found\"}" `B.isInfixOf` l ] `shouldBe` [ "nixtune_catalog_files{stage=\"found\"} 0" ]
  it "is written whole, leaving nothing beside it, and says why when it cannot be" $ do
    tmp <- getTemporaryDirectory
    pid <- getProcessID
    let path = tmp <> "/nixtune-catalog-report-" <> show pid <> ".prom"
    write path report `shouldReturn` Nothing
    B.readFile path `shouldReturn` render report
    doesFileExist (path <> ".tmp") `shouldReturn` False
    removeFile path
    problem <- write "/nonexistent-directory/status.prom" report
    problem `shouldSatisfy` maybe False (\m -> take 7 m == "status:")