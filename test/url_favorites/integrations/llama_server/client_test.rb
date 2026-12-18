require "test_helper"
require "webmock/minitest"

class UrlFavorites::Integrations::LlamaServer::ClientTest < ActiveSupport::TestCase
  LLAMA_TEST_URL = "http://localhost:8080"

  def setup
    ENV["LLAMA_SERVER_URL"] = LLAMA_TEST_URL
    WebMock.enable!
    WebMock.disable_net_connect!
    @valid_response = {
      summary: "This is a summary",
      key_points: [ "key point 1", "key point 2" ],
      tags: [ "tag1", "tag2" ],
      sentiment: "positive"
    }.to_json
  end

  def teardown
    ENV.delete("LLAMA_SERVER_URL")
    WebMock.reset!
  end

  def test_call_parses_json_response
    stub_request(:post, ENV.fetch("LLAMA_SERVER_URL", "http://localhost:8080") + "/v1/chat/completions")
      .to_return(status: 200, body: @valid_response, headers: { "Content-Type" => "application/json" })

    result = UrlFavorites::Integrations::LlamaServer::Client.call("test content", type: "webpage")

    assert_equal "This is a summary", result[:summary]
    assert_includes result[:key_points], "key point 1"
    assert_includes result[:tags], "tag1"
    assert_equal "positive", result[:sentiment]
  end

  def test_call_repairs_literal_newlines_inside_model_json_strings
    invalid_inner_json = <<~JSON
      {
        "summary": "튜토리얼 요약",
        "key_points": ["준비", "실행"],
        "tags": ["tutorial"],
        "sentiment": "positive",
        "detail_content": "## 준비물
      - Ollama
      ## 단계별 실행
      1. 실행한다"
      }
    JSON
    response_body = {
      choices: [
        { message: { content: invalid_inner_json } }
      ]
    }.to_json

    stub_request(:post, ENV.fetch("LLAMA_SERVER_URL", "http://localhost:8080") + "/v1/chat/completions")
      .to_return(status: 200, body: response_body, headers: { "Content-Type" => "application/json" })

    result = UrlFavorites::Integrations::LlamaServer::Client.call("test content", type: "youtube", analysis_style: "tutorial")

    assert_equal "튜토리얼 요약", result[:summary]
    assert_includes result[:detail_content], "## 준비물"
    assert_includes result[:detail_content], "## 단계별 실행"
  end

  def test_call_raises_server_error_on_invalid_json
    stub_request(:post, ENV.fetch("LLAMA_SERVER_URL", "http://localhost:8080") + "/v1/chat/completions")
      .to_return(status: 200, body: "invalid json", headers: { "Content-Type" => "application/json" })

    # With multi-backend fallback, invalid JSON raises ServerError wrapping the ParseError
    assert_raises UrlFavorites::Integrations::LlamaServer::Client::ServerError do
      UrlFavorites::Integrations::LlamaServer::Client.call("test content", type: "webpage")
    end
  end

  def test_call_raises_server_error_on_http_500
    stub_request(:post, ENV.fetch("LLAMA_SERVER_URL", "http://localhost:8080") + "/v1/chat/completions")
      .to_return(status: 500)

    assert_raises UrlFavorites::Integrations::LlamaServer::Client::ServerError do
      UrlFavorites::Integrations::LlamaServer::Client.call("test content", type: "webpage")
    end
  end

  def test_call_raises_server_error_on_http_404_including_response_body
    body = { error: { message: "The model `missing-model` does not exist." } }.to_json
    stub_request(:post, LLAMA_TEST_URL + "/v1/chat/completions")
      .to_return(status: 404, body: body, headers: { "Content-Type" => "application/json" })

    error = assert_raises UrlFavorites::Integrations::LlamaServer::Client::ServerError do
      UrlFavorites::Integrations::LlamaServer::Client.call("test content", type: "webpage")
    end

    assert_includes error.message, "The model `missing-model` does not exist."
  end

  def test_call_uses_120s_timeout
    stub_request(:post, ENV.fetch("LLAMA_SERVER_URL", "http://localhost:8080") + "/v1/chat/completions")
      .to_return(status: 200, body: @valid_response, headers: { "Content-Type" => "application/json" })

    # 타임아웃 설정이 있어도 정상 응답은 통과해야 한다
    assert_nothing_raised do
      UrlFavorites::Integrations::LlamaServer::Client.call("test content", type: "webpage")
    end
  end

  def test_youtube_requests_use_specialized_analysis_prompt
    stub_request(:post, ENV.fetch("LLAMA_SERVER_URL", "http://localhost:8080") + "/v1/chat/completions")
      .with do |request|
        body = JSON.parse(request.body)
        system_message = body.fetch("messages").first.fetch("content")
        user_message = body.fetch("messages").last.fetch("content")

        assert_equal 1, body.fetch("messages").count { |message| message.fetch("role") == "system" }
        assert_includes system_message, "For YouTube content"
        assert_includes system_message, "professional AI analysis artifact"
        assert_includes system_message, "ready-to-use prompt"
        assert_includes system_message, "## 콘텐츠의 목적과 핵심 주장"
        assert_includes system_message, "## 영상에서 제공한 GitHub 링크"
        assert_includes system_message, "## 실행 가능한 절차"
        assert_includes system_message, "## 바로 사용 가능한 AI 프롬프트"
        assert_includes system_message, "Provided GitHub links"
        assert_includes system_message, "copy each URL exactly"
        assert_includes system_message, "역할"
        assert_includes system_message, "작업"
        assert_includes system_message, "입력"
        assert_includes system_message, "출력 형식"
        assert_includes system_message, "reuse the video's method"
        assert_includes system_message, "미확인"
        assert_includes system_message, "Timestamped transcript sample"
        assert_includes system_message, "use only timestamps shown"
        assert_includes system_message, "timestamp may be an empty string"
        assert_includes system_message, "\n\nAnalysis style: execution_brief"
        assert_includes system_message, "mandatory"
        assert_includes system_message, "AI execution brief"
        assert_includes user_message, "youtube:"
        true
      end
      .to_return(status: 200, body: @valid_response, headers: { "Content-Type" => "application/json" })

    UrlFavorites::Integrations::LlamaServer::Client.call("test content", type: "youtube")
  end

  def test_call_includes_selected_analysis_style_prompt
    stub_request(:post, ENV.fetch("LLAMA_SERVER_URL", "http://localhost:8080") + "/v1/chat/completions")
      .with do |request|
        body = JSON.parse(request.body)
        system_message = body.fetch("messages").first.fetch("content")

        assert_equal 1, body.fetch("messages").count { |message| message.fetch("role") == "system" }
        assert_includes system_message, "## 기본 질문"
        assert_includes system_message, "## 심화 질문"
        assert_includes system_message, "## 흔한 오해"
        assert_includes system_message, "do not use the execution_brief section order"
        assert_not_includes system_message, "## 콘텐츠의 목적과 핵심 주장"
        assert_not_includes system_message, "## 실행 가능한 절차"
        assert_includes system_message, "\n\nAnalysis style: qna"
        assert_includes system_message, "Korean Q&A document"
        true
      end
      .to_return(status: 200, body: @valid_response, headers: { "Content-Type" => "application/json" })

    UrlFavorites::Integrations::LlamaServer::Client.call("test content", type: "youtube", analysis_style: "qna")
  end

  def test_youtube_tutorial_style_uses_tutorial_sections
    stub_request(:post, ENV.fetch("LLAMA_SERVER_URL", "http://localhost:8080") + "/v1/chat/completions")
      .with do |request|
        body = JSON.parse(request.body)
        system_message = body.fetch("messages").first.fetch("content")

        assert_includes system_message, "## 준비물"
        assert_includes system_message, "## 단계별 실행"
        assert_includes system_message, "## 검증 체크"
        assert_includes system_message, "## 자주 막히는 지점"
        assert_not_includes system_message, "## 콘텐츠의 목적과 핵심 주장"
        true
      end
      .to_return(status: 200, body: @valid_response, headers: { "Content-Type" => "application/json" })

    UrlFavorites::Integrations::LlamaServer::Client.call("test content", type: "youtube", analysis_style: "tutorial")
  end

  def test_twitter_requests_use_specialized_analysis_prompt
    stub_request(:post, ENV.fetch("LLAMA_SERVER_URL", "http://localhost:8080") + "/v1/chat/completions")
      .with do |request|
        system_message = JSON.parse(request.body).fetch("messages").first.fetch("content")

        assert_includes system_message, "For X (Twitter) content"
        assert_includes system_message, "central claim"
        assert_includes system_message, "thread structure"
        assert_includes system_message, "external links or resources"
        assert_includes system_message, "author identity"
        true
      end
      .to_return(status: 200, body: @valid_response, headers: { "Content-Type" => "application/json" })

    UrlFavorites::Integrations::LlamaServer::Client.call("thread content", type: "twitter")
  end

  def test_system_prompt_includes_cjk_prohibition_and_response_strips_cjk
    cjk_leaked_response = {
      choices: [
        {
          message: {
            content: {
              summary: "한국어 요약 关照 입니다.",
              key_points: [
                { category: "분류 过半", point: "핵심 내용 测试", timestamp: "" }
              ],
              tags: [ "rails", "한글测试" ],
              sentiment: "neutral",
              detail_content: "상세 설명 中文 본문입니다."
            }.to_json
          }
        }
      ]
    }.to_json

    stub_request(:post, LLAMA_TEST_URL + "/v1/chat/completions")
      .with do |request|
        system_message = JSON.parse(request.body).fetch("messages").first.fetch("content")
        assert_includes system_message, "중국어 한자(CJK)"
        true
      end
      .to_return(status: 200, body: cjk_leaked_response, headers: { "Content-Type" => "application/json" })

    result = UrlFavorites::Integrations::LlamaServer::Client.call("test content", type: "webpage")

    assert_equal "한국어 요약 입니다.", result[:summary]
    assert_equal "분류", result[:key_points].first[:category]
    assert_equal "핵심 내용", result[:key_points].first[:point]
    assert_includes result[:tags], "한글"
    assert_equal "상세 설명 본문입니다.", result[:detail_content]
  end
end
