module Main (main) where

import EpisodeSpec qualified
import FlacSpec qualified
import IdentifySpec qualified
import JsonSpec qualified
import LibrarySpec qualified
import NameSpec qualified
import NamingSpec qualified
import NfoSpec qualified
import PlanSpec qualified
import PrintSpec qualified
import ProbeSpec qualified
import PsqlSpec qualified
import ReleaseSpec qualified
import RetagSpec qualified
import ShelveSpec qualified
import Test.Hspec
import TidySpec qualified
import VerdictSpec qualified
import WalkSpec qualified

main :: IO ()
main = hspec $ do
  ReleaseSpec.spec
  EpisodeSpec.spec
  NamingSpec.spec
  NfoSpec.spec
  PlanSpec.spec
  LibrarySpec.spec
  JsonSpec.spec
  ProbeSpec.spec
  WalkSpec.spec
  PsqlSpec.spec
  PrintSpec.spec
  VerdictSpec.spec
  NameSpec.spec
  FlacSpec.spec
  IdentifySpec.spec
  RetagSpec.spec
  ShelveSpec.spec
  TidySpec.spec
