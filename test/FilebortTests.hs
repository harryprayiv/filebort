module Main (main) where

import AnalyseSpec qualified
import ApiSpec qualified
import AskSpec qualified
import AuditSpec qualified
import DeskSpec qualified
import EpisodeSpec qualified
import FlacSpec qualified
import IdentifySpec qualified
import JsonSpec qualified
import LevelsSpec qualified
import LibrarySpec qualified
import MachineSpec qualified
import NameSpec qualified
import NamingSpec qualified
import NfoSpec qualified
import PaceSpec qualified
import PlanSpec qualified
import PrintSpec qualified
import ProbeSpec qualified
import PsqlSpec qualified
import ReleaseSpec qualified
import ReportSpec qualified
import RetagSpec qualified
import SettingsSpec qualified
import ShelveSpec qualified
import SoundSpec qualified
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
  AuditSpec.spec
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
  PaceSpec.spec
  MachineSpec.spec
  ReportSpec.spec
  SoundSpec.spec
  AnalyseSpec.spec
  ApiSpec.spec
  SettingsSpec.spec
  LevelsSpec.spec
  AskSpec.spec
  DeskSpec.spec
