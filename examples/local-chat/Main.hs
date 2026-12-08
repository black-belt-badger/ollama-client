{-# LANGUAGE OverloadedStrings #-}

module Main (main) where

import Ollama.Native.Contracts (mkModel)
import OllamaExamples (askLocal, explainFailure)

main :: IO ()
main = case mkModel "your-local-model" of
  Nothing -> fail "Invalid model name"
  Just model -> askLocal model >>= either (fail . explainFailure) print
